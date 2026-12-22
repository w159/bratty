import AppKit
import os
import BrattyTokens
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import WebKit

// Browser extensions for the browser tab, on WKWebExtension. Off by default. Every extension is a
// private copy under <state dir>/extensions; nothing runs from where the user picked it. No store
// download and no native messaging.

@MainActor
@Observable
final class WebExtensions: NSObject {
    static let shared = WebExtensions()
    static let enabledKey = "webExtensions"
    static let warning = "Some Chrome extensions will not work here. An extension can read and change "
        + "the pages it is allowed on, including what you type into them."
    static let hostTabNote = "Tabs that go through an ssh host never get extensions."
    static let reloadText = "Open pages keep running extension scripts until you reload them."

    struct Record: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var version: String
        var enabled: Bool
        /// What the user agreed to; only these are granted.
        var permissions: [String]
        var sites: [String]
    }

    struct Question {
        var title: String
        var detail: String
        var allow: String
        var deny: String
    }

    struct Refused: LocalizedError, Equatable {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private(set) var records: [Record] = []
    private(set) var loadErrors: [String: String] = [:]
    private(set) var isEnabled = false
    /// Set when something is switched off while tabs are open: WebKit leaves injected scripts running.
    private(set) var reloadNotice: String?

    /// Every consent goes through here (the tests replace it). The alert's default is to refuse.
    @ObservationIgnored var ask: @MainActor (Question) -> Bool = { WebExtensions.alert($0).runModal() == .alertSecondButtonReturn }
    @ObservationIgnored let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let controller: WKWebExtensionController
    @ObservationIgnored private(set) var contexts: [String: WKWebExtensionContext] = [:]
    @ObservationIgnored private let persistent: Bool
    @ObservationIgnored private var tabs: [ExtensionTab] = []
    @ObservationIgnored private weak var activeWeb: WKWebView?
    @ObservationIgnored private lazy var window = ExtensionWindow(owner: self)
    @ObservationIgnored private var windowOpened = false
    @ObservationIgnored private var work: Task<Void, Never>?

    /// `dataStore` nil is the persistent default; the tests pass a non-persistent one.
    init(stateDir: URL = BrattyPaths().stateDir, defaults: UserDefaults = .standard,
         dataStore: WKWebsiteDataStore? = nil) {
        directory = stateDir.appendingPathComponent("extensions", isDirectory: true)
        self.defaults = defaults
        persistent = dataStore == nil
        let configuration: WKWebExtensionController.Configuration = dataStore == nil ? .default() : .nonPersistent()
        configuration.defaultWebsiteDataStore = dataStore ?? .default()
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
        records = (try? JSONDecoder().decode([Record].self, from: Data(contentsOf: index))) ?? []
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        if isEnabled { sync() }
    }

    private var index: URL { directory.appendingPathComponent("index.json") }
    func copy(of id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }

    // MARK: - Surface for the browser tab

    /// Call before the web view is made: WebKit copies the configuration.
    func attach(to configuration: WKWebViewConfiguration) {
        guard isEnabled else { return }
        configuration.webExtensionController = controller
    }

    func tabOpened(_ web: WKWebView) {
        // A view made while the switch was off has no controller and stays without extensions.
        guard web.configuration.webExtensionController === controller, tab(for: web) == nil else { return }
        if !windowOpened {
            windowOpened = true
            controller.didOpenWindow(window)
        }
        let tab = ExtensionTab(web: web, owner: self)
        tabs.append(tab)
        controller.didOpenTab(tab)
        activate(web)
    }

    func tabClosed(_ web: WKWebView) {
        guard let tab = tab(for: web) else { return }
        controller.didCloseTab(tab, windowIsClosing: false)
        tabs.removeAll { $0 === tab || $0.web == nil }
    }

    func toolbarMenu(for web: WKWebView) -> NSMenu? {
        guard isEnabled, let tab = tab(for: web) else { return nil }
        activate(web)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for record in records {
            guard let context = contexts[record.id], hasAction(context.webExtension),
                  let action = context.action(for: tab) else { continue }
            var title = action.label.isEmpty ? record.name : action.label
            if !action.badgeText.isEmpty { title += " (\(action.badgeText))" }
            let item = ActionItem(title: title) { [weak context, weak tab] in
                guard let context, let tab else { return }
                context.performAction(for: tab)
            }
            item.image = action.icon(for: CGSize(width: 16, height: 16))
            item.isEnabled = action.isEnabled
            menu.addItem(item)
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func hasAction(_ ext: WKWebExtension) -> Bool {
        ["action", "browser_action", "page_action"].contains { ext.manifest[$0] != nil }
    }

    private func tab(for web: WKWebView) -> ExtensionTab? { tabs.first { $0.web === web } }

    private func activate(_ web: WKWebView) {
        guard activeWeb !== web, let tab = tab(for: web) else { return }
        let previous = activeWeb.flatMap { self.tab(for: $0) }
        activeWeb = web
        controller.didActivateTab(tab, previousActiveTab: previous)
    }

    fileprivate var openTabs: [ExtensionTab] { tabs.filter { $0.web != nil } }
    fileprivate var activeTab: ExtensionTab? { activeWeb.flatMap { tab(for: $0) } ?? openTabs.last }
    fileprivate var theWindow: ExtensionWindow { window }

    // MARK: - Switches and loading

    func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: Self.enabledKey)
        isEnabled = on
        noteSwitch(on)
        sync()
    }

    func setEnabled(_ on: Bool, id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].enabled = on
        noteSwitch(on)
        try? save()
        sync()
    }

    /// Unloading does not undo a script already in a page; reloading could lose what the user typed.
    private func noteSwitch(_ on: Bool) {
        if on { reloadNotice = nil } else if !openTabs.isEmpty { reloadNotice = Self.reloadText }
    }

    /// Returns when loading and unloading asked for so far is done.
    func ready() async { await work?.value }

    /// Make the loaded contexts match the switches. Runs one at a time, in order.
    private func sync() {
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            await self?.apply()
        }
    }

    private func apply() async {
        let wanted = isEnabled ? records.filter(\.enabled) : []
        for (id, context) in contexts where !wanted.contains(where: { $0.id == id }) {
            try? controller.unload(context)
            contexts[id] = nil
        }
        for record in wanted where contexts[record.id] == nil {
            do {
                let ext = try await WKWebExtension(resourceBaseURL: copy(of: record.id))
                // The switch or the record may have changed while WebKit was reading.
                guard isEnabled, records.contains(where: { $0.id == record.id && $0.enabled }) else { continue }
                let context = WKWebExtensionContext(for: ext)
                context.uniqueIdentifier = record.id
                context.hasAccessToPrivateData = !persistent
                grant(record, to: context)
                try controller.load(context)
                contexts[record.id] = context
                loadErrors[record.id] = nil
            } catch {
                loadErrors[record.id] = error.localizedDescription
            }
        }
    }

    private func grant(_ record: Record, to context: WKWebExtensionContext) {
        for name in record.permissions {
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: name))
        }
        for site in record.sites {
            guard let pattern = try? WKWebExtension.MatchPattern(string: site) else { continue }
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        context.setPermissionStatus(.deniedExplicitly, for: .nativeMessaging)
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
    }

    // MARK: - Install and remove

    /// Copy a folder or zip in, check it, ask, then keep it. nil when the user says no.
    @discardableResult
    func install(from source: URL) async throws -> Record? {
        let fm = FileManager.default
        let kind = source.pathExtension.lowercased()
        if kind == "crx" { throw Refused("A .crx file is not supported. Unzip it and install the folder.") }
        var isFolder: ObjCBool = false
        let resolved = source.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isFolder) else { throw Refused("The file does not exist.") }
        guard isFolder.boolValue || kind == "zip" else { throw Refused("Choose a folder or a .zip file.") }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let staging = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let files = staging.appendingPathComponent("files", isDirectory: true)
        if isFolder.boolValue {
            try fm.copyItem(at: resolved, to: files)
        } else {
            // Check and extract the same private bytes.
            let data = try Data(contentsOf: resolved)
            try ZipCheck.check(data)
            let zip = staging.appendingPathComponent("a.zip")
            try data.write(to: zip)
            try fm.createDirectory(at: files, withIntermediateDirectories: false)
            try await Self.unzip(zip, into: files)
        }
        try Self.refuseSpecialFiles(in: files)
        let root = try Self.manifestRoot(files)
        let ext = try await Self.load(root)

        let permissions = ext.requestedPermissions.map(\.rawValue)
            .filter { $0 != WKWebExtension.Permission.nativeMessaging.rawValue }.sorted()
        let sites = ext.allRequestedMatchPatterns.map(\.string).sorted()
        let record = Record(id: UUID().uuidString, name: ext.displayName ?? "", version: ext.version ?? "",
                            enabled: true, permissions: permissions, sites: sites)
        guard ask(Question(title: "Install \"\(record.name)\" \(record.version)?",
                           detail: Self.describe(record) + "\n\n" + Self.warning,
                           allow: "Install", deny: "Cancel")) else { return nil }
        try fm.moveItem(at: root, to: copy(of: record.id))
        records.append(record)
        do { try save() } catch {
            records.removeAll { $0.id == record.id }
            try? fm.removeItem(at: copy(of: record.id))
            throw error
        }
        sync()
        await ready()
        return record
    }

    func remove(id: String) async throws {
        await ready()
        if let context = contexts[id] {
            noteSwitch(false)
            let types = WKWebExtensionController.allExtensionDataTypes
            let data = await controller.dataRecord(ofTypes: types, for: context)
            try? controller.unload(context)
            contexts[id] = nil
            if let data { await controller.removeData(ofTypes: types, from: [data]) }
        }
        if FileManager.default.fileExists(atPath: copy(of: id).path) {
            try FileManager.default.removeItem(at: copy(of: id))
        }
        records.removeAll { $0.id == id }
        loadErrors[id] = nil
        try save()
    }

    static func describe(_ record: Record) -> String {
        "Permissions: \(record.permissions.isEmpty ? "none" : record.permissions.joined(separator: ", "))\n"
            + "Sites: \(record.sites.isEmpty ? "none" : record.sites.joined(separator: ", "))"
    }

    private static func load(_ root: URL) async throws -> WKWebExtension {
        let manifest = root.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any],
              let format = json["manifest_version"] as? Int, format == 2 || format == 3,
              json["name"] is String, json["version"] is String
        else { throw Refused("manifest.json is not a valid extension manifest.") }
        let ext: WKWebExtension
        do { ext = try await WKWebExtension(resourceBaseURL: root) } catch {
            throw Refused("The extension cannot be loaded: \(error.localizedDescription)")
        }
        guard ext.displayName?.isEmpty == false, ext.version?.isEmpty == false else {
            throw Refused("manifest.json has no usable name or version.")
        }
        return ext
    }

    /// The folder holding manifest.json: the top, or the only folder in it (a zipped folder).
    private static func manifestRoot(_ top: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: top.appendingPathComponent("manifest.json").path) { return top }
        let entries = try fm.contentsOfDirectory(atPath: top.path).filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
        if entries.count == 1 {
            let inner = top.appendingPathComponent(entries[0], isDirectory: true)
            if fm.fileExists(atPath: inner.appendingPathComponent("manifest.json").path) { return inner }
        }
        throw Refused("No manifest.json found.")
    }

    private static func refuseSpecialFiles(in top: URL) throws {
        let fm = FileManager.default
        func type(_ path: String) throws -> FileAttributeType? {
            try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        }
        guard try type(top.path) == .typeDirectory else { throw Refused("Symlinks are not allowed.") }
        for name in try fm.subpathsOfDirectory(atPath: top.path) {
            let kind = try type(top.path + "/" + name)
            guard kind == .typeRegular || kind == .typeDirectory else {
                throw Refused("Symlinks and special files are not allowed: \(name)")
            }
        }
    }

    /// The sizes a zip declares can lie, so the folder is measured while unzip writes it: over
    /// `limit`, unzip is killed and the folder deleted. So too after `timeout` and when the task is
    /// cancelled. No waitUntilExit: after an await it can spin a run loop that never hears of the exit.
    @concurrent nonisolated static func unzip(_ zip: URL, into folder: URL, limit: Int = ZipCheck.maxBytes,
                                              timeout: Duration = .seconds(60)) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-qq", "-n", zip.path, "-d", folder.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        let child = OSAllocatedUnfairLock(initialState: Child())
        // True: the time limit ended it.
        let watch = Task {
            let end = ContinuousClock.now + timeout
            while !Task.isCancelled {
                let late = ContinuousClock.now >= end
                if late || bytes(in: folder) > limit {
                    child.withLock { $0.stop() }
                    return late
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        defer { watch.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                // Set before run(): the one place that resumes once unzip has started.
                process.terminationHandler = { _ in
                    child.withLock { $0.exited = true }
                    done.resume()
                }
                do { try process.run() } catch { return done.resume(throwing: error) }
                let pid = process.processIdentifier
                child.withLock {
                    $0.pid = pid
                    if $0.stopped { $0.stop() }
                }
            }
        } onCancel: {
            child.withLock { $0.stop() }
        }
        watch.cancel()
        let late = await watch.value && process.terminationReason == .uncaughtSignal
        // Measured again: unzip may have finished between two looks.
        let over = bytes(in: folder) > limit
        if over || late || Task.isCancelled {
            try? FileManager.default.removeItem(at: folder)
            try Task.checkCancellation()
            throw Refused(over ? "The zip is too large."
                               : "Unpacking the zip took too long (over \(timeout.components.seconds) seconds).")
        }
        guard process.terminationStatus == 0 else {
            // After a signal, terminationStatus is the signal's number.
            let how = process.terminationReason == .uncaughtSignal ? "signal" : "exit status"
            throw Refused("The zip file could not be unpacked (unzip \(how) \(process.terminationStatus)).")
        }
    }

    /// The running unzip, as the watcher, cancellation and the exit handler see it.
    private struct Child: Sendable {
        var pid: pid_t = 0
        var stopped = false
        var exited = false

        /// Asked before the pid is known: killed as soon as it is.
        mutating func stop() {
            stopped = true
            if pid > 0, !exited { kill(pid, SIGKILL) }
        }
    }

    private nonisolated static func bytes(in folder: URL) -> Int {
        let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        while let file = walk?.nextObject() as? URL {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return total
    }

    static func alert(_ question: Question) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.detail
        // First button takes Return: it is always the refusal.
        alert.addButton(withTitle: question.deny)
        alert.addButton(withTitle: question.allow).keyEquivalent = ""
        return alert
    }

    // MARK: - Run-time permission requests

    /// Ask for `items`; a yes is remembered in the record, anything else grants nothing.
    fileprivate func consent<T: Hashable>(_ items: Set<T>, sites: Bool, context: WKWebExtensionContext,
                                          name: (T) -> String) -> Set<T> {
        let id = context.uniqueIdentifier
        guard isEnabled, !items.isEmpty, let record = records.first(where: { $0.id == id }) else { return [] }
        let names = items.map(name).sorted()
        guard ask(Question(title: "Allow \"\(record.name)\" more access?",
                           detail: (sites ? "Sites: " : "Permissions: ") + names.joined(separator: ", "),
                           allow: "Allow", deny: "Don't Allow")),
              let i = records.firstIndex(where: { $0.id == id }) else { return [] }
        if sites {
            records[i].sites = Set(records[i].sites + names).sorted()
        } else {
            records[i].permissions = Set(records[i].permissions + names).sorted()
        }
        try? save()
        return items
    }
}

// MARK: - WKWebExtensionControllerDelegate

extension WebExtensions: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        openTabs.isEmpty ? [] : [theWindow]
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        openTabs.isEmpty ? nil : theWindow
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let askable = permissions.filter { $0 != .nativeMessaging }
        completionHandler(consent(askable, sites: false, context: extensionContext) { $0.rawValue }, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(consent(matchPatterns, sites: true, context: extensionContext) { $0.string }, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        // For this run only: a single address is not kept as a site in the record.
        let id = extensionContext.uniqueIdentifier
        guard isEnabled, !urls.isEmpty, let record = records.first(where: { $0.id == id }),
              ask(Question(title: "Allow \"\(record.name)\" to read these pages?",
                           detail: urls.map(\.absoluteString).sorted().joined(separator: "\n"),
                           allow: "Allow", deny: "Don't Allow"))
        else { return completionHandler([], nil) }
        completionHandler(urls, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let web = activeTab?.web, web.window != nil, let popover = action.popupPopover else {
            return completionHandler(Refused("No browser tab to show the popup on."))
        }
        let anchor = NSRect(x: web.bounds.maxX - 24, y: web.isFlipped ? 0 : web.bounds.maxY - 1, width: 1, height: 1)
        popover.behavior = .transient
        popover.show(relativeTo: anchor, of: web, preferredEdge: web.isFlipped ? .maxY : .minY)
        completionHandler(nil)
    }

    // Native messaging is refused.
    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        replyHandler(nil, Refused("Native messaging is not supported."))
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                connectUsing port: WKWebExtension.MessagePort,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(Refused("Native messaging is not supported."))
    }
}

// MARK: - What the extension sees of the browser

/// One window holding every browser tab.
@MainActor
private final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    private weak var owner: WebExtensions?
    init(owner: WebExtensions) { self.owner = owner }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { owner?.openTabs ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { owner?.activeTab }
}

@MainActor
private final class ExtensionTab: NSObject, WKWebExtensionTab {
    weak var web: WKWebView?
    private weak var owner: WebExtensions?
    init(web: WKWebView, owner: WebExtensions) {
        self.web = web
        self.owner = owner
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { web }
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner?.theWindow }
    func url(for context: WKWebExtensionContext) -> URL? { web?.url }
    func title(for context: WKWebExtensionContext) -> String? { web?.title }
}

private final class ActionItem: NSMenuItem {
    private var run: @MainActor () -> Void = {}

    convenience init(title: String, run: @escaping @MainActor () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
    }

    @MainActor @objc private func fire() { run() }
}

// MARK: - Zip check

/// Read the zip's central directory (what unzip follows) and refuse it before anything is written.
enum ZipCheck {
    static let maxEntries = 20_000
    static let maxBytes = 256 << 20

    static func check(_ data: Data) throws {
        let bytes = [UInt8](data)
        let bad = WebExtensions.Refused("The zip file is damaged or not supported.")
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard bytes.count >= 22, bytes.count <= maxBytes else { throw bad }
        var end = bytes.count - 22
        while end >= 0, u32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= 0 else { throw bad }
        var at = u32(end + 16)
        var count = 0, total = 0
        while at + 46 <= end, u32(at) == 0x0201_4b50 {
            let length = u16(at + 28), next = at + 46 + length + u16(at + 30) + u16(at + 32)
            guard next <= end else { throw bad }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + length)], as: UTF8.self)
            if name.isEmpty || name.hasPrefix("/") || name.contains("\\") || name.contains("\0")
                || name.split(separator: "/").contains("..") {
                throw WebExtensions.Refused("The zip has a path that leaves its folder: \(name)")
            }
            let type = (u32(at + 38) >> 16) & 0o170000
            if type != 0 && type != 0o100000 && type != 0o040000 {
                throw WebExtensions.Refused("The zip has a symlink or special file: \(name)")
            }
            count += 1
            total += u32(at + 24)
            guard count <= maxEntries, total <= maxBytes else { throw WebExtensions.Refused("The zip is too large.") }
            at = next
        }
        guard at == end, count > 0, count == u16(end + 10) else { throw bad }
    }
}

// MARK: - Settings view

struct WebExtensionsView: View {
    var model = WebExtensions.shared
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Browser extensions", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
            Text(WebExtensions.warning + " Changes to the main switch apply to new browser tabs. "
                 + WebExtensions.hostTabNote)
                .font(.callout).foregroundStyle(BrattyTokens.Colors.textSecondary.color).fixedSize(horizontal: false, vertical: true)
            if let notice = model.reloadNotice {
                Text(notice).font(.callout).foregroundStyle(BrattyTokens.Colors.warning.color).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.records) { record in
                Divider()
                HStack {
                    Text(record.name).bold()
                    Text(record.version).foregroundStyle(BrattyTokens.Colors.textSecondary.color)
                    Spacer()
                    Toggle("On", isOn: Binding(get: { record.enabled }, set: { model.setEnabled($0, id: record.id) }))
                    Button("Remove") {
                        Task {
                            do { try await model.remove(id: record.id) } catch { failure = error.localizedDescription }
                        }
                    }
                }
                Text(WebExtensions.describe(record))
                    .font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let error = model.loadErrors[record.id] {
                    Text(error).font(.caption).foregroundStyle(BrattyTokens.Colors.stateFailed.color)
                }
            }
            Button("Install from Folder or Zip...") { choose() }
            if let failure { Text(failure).foregroundStyle(BrattyTokens.Colors.stateFailed.color).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        // .crx is selectable so that the refusal can say what to do.
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: "crx")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        failure = nil
        Task {
            do { try await model.install(from: url) } catch { failure = error.localizedDescription }
        }
    }
}
