import AppKit
import BrattyTerminal
import ImageIO
import BrattyTerminal
import BrattyTokens
import UniformTypeIdentifiers

private typealias T = BrattyTokens

extension RemoteEditor: ThemedContent {
    func themeChanged(_ background: NSColor?) { retheme(background) }
}

/// The markdown preview of a host's file: no force-click preview, which would load the link from this Mac.
final class NoLinkPreviewTextView: NSTextView {
    override func quickLook(with event: NSEvent) {}
}

/// What to do when the server's copy changed since it was loaded or last saved.
enum EditorConflict { case overwrite, reload, cancel }
enum EditorCloseChoice { case save, discard, cancel }

/// Bitmap images from a remote host. The bytes are untrusted: the cap and the thumbnail size bound the memory.
enum RemoteImage {
    static let maxBytes = 25 * 1024 * 1024
    static let maxPixels = 4096

    /// By name only, to skip downloading a big file that cannot be one; `thumbnail` decides.
    static func looksLikeImage(_ name: String) -> Bool {
        guard let t = UTType(filenameExtension: (name as NSString).pathExtension.lowercased()) else { return false }
        return t.conforms(to: .image) && !t.conforms(to: .svg)
    }

    static func decode(_ data: Data) async -> CGImage? { await Task.detached { thumbnail(data) }.value }

    /// The first frame of a bitmap image, at most `maxPixels` on a side and never larger than the file's own size;
    /// nil for anything else (text, SVG, PDF, damage).
    static func thumbnail(_ data: Data) -> CGImage? {
        guard data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let id = CGImageSourceGetType(source), let type = UTType(id as String),
              type.conforms(to: .image), !type.conforms(to: .svg), CGImageSourceGetCount(source) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longest = max(props?[kCGImagePropertyPixelWidth] as? Int ?? 0, props?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        // The thumbnail size also scales small images up, so it is capped at the real size.
        let limit = longest > 0 ? min(longest, maxPixels) : maxPixels
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ] as CFDictionary)
    }

    static func sizeText(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// A remote text file in a content tab: downloaded to a private temp file, edited here, saved back
/// through the atomic Replace upload.
@MainActor
final class RemoteEditor: NSObject, PaneContent, NSTextViewDelegate {
    static let maxBytes = 5 * 1024 * 1024

    enum State: Equatable { case loading, loaded, image, refused(String) }

    let fileSystem: any RemoteFileSystem
    /// Opened by a single click in Files: replaced by the next one. Editing keeps it.
    var isPreview = false
    let path: String
    private(set) var state = State.loading
    private(set) var saving = false
    private(set) var errorText: String?
    /// The toolbar's line about the file, e.g. mixed line endings.
    var notice: String { root.notice.stringValue }

    /// The title, dirty dot or listing changed.
    var onChange: () -> Void = {}
    var onSaved: () -> Void = {}
    var onDownload: () -> Void = {}
    /// A link in the preview of a file on the host.
    var onLink: (URL) -> Void = { GhosttyRuntime.openURL($0) }

    // Seams: the tests answer these.
    lazy var resolveConflict: (@escaping (EditorConflict) -> Void) -> Void = { [weak self] done in
        self?.ask("“\(self?.name ?? "")” changed on the server.", ["Cancel", "Overwrite", "Reload from Server"]) {
            done([.cancel, .overwrite, .reload][$0])
        }
    }
    lazy var confirmGone: (@escaping (Bool) -> Void) -> Void = { [weak self] done in
        self?.ask("“\(self?.name ?? "")” is no longer on the server.", ["Cancel", "Save Anyway"]) { done($0 == 1) }
    }
    lazy var confirmClose: (@escaping (EditorCloseChoice) -> Void) -> Void = { [weak self] done in
        self?.ask("Save changes to “\(self?.name ?? "")”?", ["Save", "Cancel", "Discard"]) {
            done([.save, .cancel, .discard][$0])
        }
    }

    private let temporary: URL
    private let size: CGFloat
    private var savedText = ""
    /// The file's line ending; the buffer may hold any.
    private var newline = "\n"
    private var bom = false
    private var remote: RemoteEntry?
    private var loadTask: Task<Void, Never>?
    private var previewWork: DispatchWorkItem?
    // Images of a markdown preview, by absolute remote path. A path is tried once; at most `maxImageAttempts` per editor.
    private var previewImages: [String: NSImage] = [:]
    private var imageTasks: [String: Task<Void, Never>] = [:]
    private var imageTried: Set<String> = []
    private static let maxImageAttempts = 48

    private let root: EditorRootView
    let textView: NSTextView
    let preview: NSTextView
    private let scroll: NSScrollView
    private let previewScroll: NSScrollView

    var name: String { (path as NSString).lastPathComponent }
    /// The picture shown for an image file.
    var shownImage: NSImage? { root.imageView.image }
    var directory: String { FilesPage.parent(path) }
    var temporaryDirectory: URL { temporary }
    var isMarkdown: Bool { ["md", "markdown", "mdx"].contains((path as NSString).pathExtension.lowercased()) }
    private(set) var hasUnsavedChanges = false

    var title: String { hasUnsavedChanges ? "• \(name)" : name }
    var toolTip: String { "\(fileSystem.displayName):\(path)" }
    var icon: String { "doc.text" }
    var view: NSView { root }
    var focusView: NSView { state == .loaded ? (root.mode == .preview ? preview : textView) : root }

    init(fileSystem: any RemoteFileSystem, path: String, stateDir: URL, font: NSFont, background: NSColor) {
        self.fileSystem = fileSystem
        self.path = path
        size = font.pointSize
        temporary = Self.directory(in: stateDir).appendingPathComponent(UUID().uuidString)
        scroll = CodeTextView.scrollableTextView()
        previewScroll = NoLinkPreviewTextView.scrollableTextView()
        textView = scroll.documentView as! NSTextView
        preview = previewScroll.documentView as! NSTextView
        root = EditorRootView(scroll: scroll, preview: previewScroll, path: path)
        super.init()

        let dark = (background.usingColorSpace(.sRGB).map { 0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent } ?? 0) < 0.5
        root.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        root.background = background
        for t in [textView, preview] { t.backgroundColor = background }
        textView.textContainerInset = NSSize(width: 8, height: 12)
        preview.textContainerInset = NSSize(width: 28, height: 24)
        preview.linkTextAttributes = [.foregroundColor: T.Colors.accent.nsColor, .cursor: NSCursor.pointingHand]
        textView.selectedTextAttributes = [.backgroundColor: T.Colors.rowSelected.nsColor]
        textView.font = font
        textView.textColor = T.Colors.textPrimary.nsColor
        textView.insertionPointColor = T.Colors.textPrimary.nsColor
        textView.typingAttributes = [.font: font, .foregroundColor: T.Colors.textPrimary.nsColor]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.delegate = self
        preview.isEditable = false
        preview.delegate = self
        scroll.verticalRulerView = LineNumberRuler(textView: textView, background: background)
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        root.save.target = self
        root.save.action = #selector(saveClicked(_:))
        root.wrap.target = self
        root.wrap.action = #selector(wrapClicked(_:))
        root.modes.target = self
        root.modes.action = #selector(modeClicked(_:))
        root.download.target = self
        root.download.action = #selector(downloadClicked(_:))
        root.modesAvailable = isMarkdown
        root.onSave = { [weak self] in self?.save() }
        root.onPreviewResize = { [weak self] in self?.renderPreview() }
        setWrap(true)
        show(.loading)
    }

    fileprivate func retheme(_ background: NSColor?) {
        guard let background else { return }
        root.appearance = T.appearance(on: background)
        root.background = background
        for t in [textView, preview] { t.backgroundColor = background }
        (scroll.verticalRulerView as? LineNumberRuler)?.background = background
        if state == .loaded {
            SyntaxColors.apply(to: textView, path: path)
            renderPreview()
        }
        root.needsDisplay = true
    }

    static func directory(in stateDir: URL) -> URL { stateDir.appendingPathComponent("edit") }

    /// Temp copies a crash left behind.
    static func removeLeftovers(in stateDir: URL) { try? FileManager.default.removeItem(at: directory(in: stateDir)) }

    // MARK: Loading

    func load() {
        show(.loading)
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let name = self.name
                let (data, entry) = try await self.fetch(self.path, as: name, keep: true) { entry in
                    if entry.size > Int64(RemoteImage.maxBytes) {
                        throw RemoteFSError.failed("This file is too large to open (\(RemoteImage.sizeText(entry.size))). The limit is 25 MB for an image and 5 MB for text.")
                    }
                    if entry.size > Int64(Self.maxBytes), !RemoteImage.looksLikeImage(name) {
                        throw RemoteFSError.failed("This file is too large to edit (over 5 MB).")
                    }
                }
                try Task.checkCancellation()
                let image = await RemoteImage.decode(data)  // off the main thread
                try Task.checkCancellation()
                self.loaded(data, entry, image)
            } catch {
                if !Task.isCancelled { self.refuse(FilesPage.text(error)) }
            }
        }
    }

    /// Download `path` through the file system to a private temp file and read it. `accept` may throw to refuse
    /// the file before its bytes move. `keep`: the editor's own file stays for saving; others are deleted.
    private func fetch(_ path: String, as localName: String, keep: Bool,
                       accept: (RemoteEntry) throws -> Void) async throws -> (Data, RemoteEntry) {
        let fileSystem = self.fileSystem, temporary = self.temporary
        let name = (path as NSString).lastPathComponent
        let entry = try await fileSystem.list(FilesPage.parent(path)).first { $0.name == name }
        guard let entry else { throw RemoteFSError.failed("“\(name)” is no longer there.") }
        try accept(entry)
        let local = temporary.appendingPathComponent(localName)
        let fm = FileManager.default
        for dir in [temporary.deletingLastPathComponent(), temporary] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        try Data().write(to: local)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: local.path)
        defer { if !keep { try? fm.removeItem(at: local) } }
        try await fileSystem.download(path, to: local)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: local.path)
        return (try await Task.detached { try Data(contentsOf: local) }.value, entry)
    }

    private func refuse(_ message: String) {
        show(.refused(message))
        onChange()
    }

    private func loaded(_ data: Data, _ entry: RemoteEntry, _ image: CGImage?) {
        if let image {
            remote = entry
            errorText = nil
            root.imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            show(.image)
            return onChange()
        }
        guard data.count <= Self.maxBytes else { return refuse("This file is too large to edit (over 5 MB).") }
        let hasBOM = data.starts(with: [0xEF, 0xBB, 0xBF])
        let body = hasBOM ? data.dropFirst(3) : data[...]
        guard !body.contains(0), var text = String(bytes: body, encoding: .utf8) else {
            return refuse("This is not a text file or a supported image.")
        }
        bom = hasBOM
        // ponytail: a file mixing endings is saved in one style; per-line endings if it ever matters.
        var pairs = 0, lfs = 0, crs = 0, previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 13 { crs += 1 }
            if byte == 10 { if previous == 13 { pairs += 1; crs -= 1 } else { lfs += 1 } }
            previous = byte
        }
        let mixed = [pairs, lfs, crs].filter { $0 > 0 }.count > 1
        newline = pairs > lfs ? "\r\n" : "\n"
        if pairs == 0, lfs == 0, crs > 0 { newline = "\r" }
        root.notice.stringValue = mixed ? "Mixed line endings: will be saved as \(newline == "\n" ? "LF" : "CRLF")." : ""
        text = Self.lineFeeds(text)
        remote = entry
        savedText = text
        textView.string = text
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        SyntaxColors.apply(to: textView, path: path)
        hasUnsavedChanges = false
        errorText = nil
        show(.loaded)
        renderPreview()
        onChange()
    }

    /// CRLF, CR and LF are each one line break.
    private static func lineFeeds(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    }

    private func show(_ new: State) {
        state = new
        if new != .loaded { root.notice.stringValue = "" }
        root.show(new)
        root.save.isEnabled = new == .loaded && hasUnsavedChanges
        showSaveState()
    }

    private func showSaveState() {
        root.status.stringValue = state != .loaded ? "" : saving ? "Saving\u{2026}" : hasUnsavedChanges ? "Edited" : "Saved"
        root.status.textColor = (hasUnsavedChanges ? T.Colors.accent : T.Colors.textTertiary).nsColor
        root.needsLayout = true
    }

    // MARK: Editing

    func textDidChange(_ notification: Notification) {
        // Bytes, not canonical equivalence: a composed / decomposed swap is a change too.
        let dirty = !textView.string.utf8.elementsEqual(savedText.utf8)
        root.save.isEnabled = dirty
        scroll.verticalRulerView?.needsDisplay = true
        if dirty != hasUnsavedChanges { hasUnsavedChanges = dirty; onChange() }
        showSaveState()
        SyntaxColors.apply(to: textView, path: path)
        guard isMarkdown else { return }
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.renderPreview() } }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func renderPreview() {
        guard isMarkdown else { return }
        // A 72-character measure, centered: the rest of a wide tab is margin.
        let pane = previewScroll.contentSize.width, measure = max(size, 14) * 36
        preview.textContainerInset = NSSize(width: max(28, ((pane - measure) / 2).rounded()), height: 24)
        // The text width less the inset and the line padding; a window not yet laid out gets a default.
        let width = previewScroll.contentSize.width - 2 * preview.textContainerInset.width - 10
        let shown = MarkdownPreview.render(textView.string, size: max(size, 14), color: T.Colors.textPrimary.nsColor,
                                           directory: directory, images: previewImages, width: width > 50 ? width : 600)
        preview.textStorage?.setAttributedString(shown)
        guard root.mode != .edit else { return }
        shown.enumerateAttribute(MarkdownPreview.imagePath, in: NSRange(location: 0, length: shown.length)) { value, _, _ in
            if let path = value as? String { loadPreviewImage(path) }
        }
    }

    /// Fetch one image for the preview, then render again. A missing or undecodable image stays its alt text.
    private func loadPreviewImage(_ path: String) {
        guard state == .loaded, !imageTried.contains(path), imageTried.count < Self.maxImageAttempts else { return }
        imageTried.insert(path)
        imageTasks[path] = Task { [weak self] in
            guard let self else { return }
            let limit = Int64(RemoteImage.maxBytes)
            if let (data, _) = try? await self.fetch(path, as: UUID().uuidString, keep: false, accept: {
                if $0.size > limit { throw RemoteFSError.failed("too large") }
            }), let image = await RemoteImage.decode(data), !Task.isCancelled {
                self.previewImages[path] = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                self.renderPreview()
            }
            self.imageTasks[path] = nil
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) { scroll.verticalRulerView?.needsDisplay = true }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            onLink(url)
        }
        return true
    }

    func setWrap(_ on: Bool) {
        root.wrap.state = on ? .on : .off
        scroll.hasHorizontalScroller = !on
        textView.isHorizontallyResizable = !on
        textView.autoresizingMask = on ? [.width] : []
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = on
        textView.textContainer?.size = NSSize(width: on ? scroll.contentSize.width : .greatestFiniteMagnitude,
                                              height: .greatestFiniteMagnitude)
        if on { textView.setFrameSize(NSSize(width: scroll.contentSize.width, height: textView.frame.height)) }
    }

    func setMode(_ mode: EditorRootView.Mode) {
        root.mode = mode
        renderPreview()
    }

    @objc private func saveClicked(_ sender: Any?) { save() }
    @objc private func wrapClicked(_ sender: Any?) { setWrap(root.wrap.state == .on) }
    @objc private func modeClicked(_ sender: Any?) { setMode(.init(rawValue: root.modes.selectedSegment) ?? .edit) }
    @objc private func downloadClicked(_ sender: Any?) { onDownload() }

    // MARK: Saving

    /// `done(true)` once the server has the text.
    func save(_ done: @escaping (Bool) -> Void = { _ in }) {
        guard state == .loaded, !saving else { return done(false) }
        saving = true
        setError(nil)
        showSaveState()
        Task {
            do {
                // ponytail: a listing gives size and mtime (to the minute over sftp); a same-size change
                // within that minute goes unseen. Compare a checksum if that ever bites.
                let entry = try await fileSystem.list(directory).first { $0.name == name }
                if let entry {
                    if entry.size != remote?.size || entry.modified != remote?.modified {
                        switch await withCheckedContinuation({ c in resolveConflict { c.resume(returning: $0) } }) {
                        case .overwrite: break
                        case .reload: saving = false; load(); return done(false)
                        case .cancel: saving = false; return done(false)
                        }
                    }
                } else if await !withCheckedContinuation({ c in confirmGone { c.resume(returning: $0) } }) {
                    saving = false
                    return done(false)
                }
                let snapshot = textView.string
                let text = Self.lineFeeds(snapshot).replacingOccurrences(of: "\n", with: newline, options: .literal)
                let local = temporary.appendingPathComponent(name)
                try Data(((bom ? "\u{FEFF}" : "") + text).utf8).write(to: local)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: local.path)
                try await fileSystem.store(local, in: directory, as: name, replacing: entry != nil)
                savedText = snapshot
                root.notice.stringValue = ""  // the server's copy now has one style
                root.needsLayout = true
                remote = try? await fileSystem.list(directory).first { $0.name == name }
                saving = false
                textDidChange(Notification(name: NSText.didChangeNotification))
                onSaved()
                done(true)
            } catch {
                saving = false
                setError(FilesPage.text(error))
                showSaveState()
                done(false)
            }
        }
    }

    private func setError(_ text: String?) {
        errorText = text
        root.error.stringValue = text ?? ""
        root.needsLayout = true
    }

    // MARK: Closing

    func canClose(completion: @escaping (Bool) -> Void) {
        guard hasUnsavedChanges else { return completion(true) }
        confirmClose { [weak self] choice in
            switch choice {
            case .save:
                guard let self, !self.saving else { return completion(false) }
                // Locked for the upload: nothing typed may be lost with the tab.
                self.textView.isEditable = false
                self.save { ok in
                    self.textView.isEditable = true
                    completion(ok && !self.hasUnsavedChanges)
                }
            case .discard: completion(true)
            case .cancel: completion(false)
            }
        }
    }

    func didClose() {
        loadTask?.cancel()
        previewWork?.cancel()
        imageTasks.values.forEach { $0.cancel() }
        try? FileManager.default.removeItem(at: temporary)
    }

    /// A sheet on the editor's window; the first button is the default. Without a window, or
    /// headless, the answer is Cancel.
    private func ask(_ message: String, _ buttons: [String], _ done: @escaping (Int) -> Void) {
        let cancel = buttons.firstIndex(of: "Cancel") ?? 0
        guard ProcessInfo.processInfo.environment["BRATTY_HEADLESS"] == nil, let window = root.window else { return done(cancel) }
        let alert = NSAlert()
        alert.messageText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.beginSheetModal(for: window) { done($0.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
    }
}

/// The toolbar over the text (and preview).
final class EditorRootView: FlippedView, NSSplitViewDelegate {
    enum Mode: Int { case edit, split, preview }

    let pathLabel = NSTextField(labelWithString: "")
    let error = NSTextField(labelWithString: "")
    let notice = NSTextField(labelWithString: "")
    let status = NSTextField(labelWithString: "")
    let save = ThemedButton(title: "Save", look: .prominent)
    let wrap = ThemedButton(title: "Wrap", look: .toggle)
    let modes = NSSegmentedControl(labels: ["Edit", "Split", "Preview"], trackingMode: .selectOne, target: nil, action: nil)
    let message = NSTextField(wrappingLabelWithString: "")
    let download = ThemedButton(title: "Download")
    var onPreviewResize: () -> Void = {}
    private var previewWidth: CGFloat = 0
    /// An image file: shown scaled down to fit, never past its own size.
    let imageView = NSImageView()
    /// The Edit / Split / Preview switch applies (a markdown file).
    var modesAvailable = false
    private let split = NSSplitView()
    private let editor: NSScrollView
    private let preview: NSScrollView
    var onSave: () -> Void = {}
    var background: NSColor = T.Colors.windowBackground.nsColor
    var mode = Mode.edit { didSet { modes.selectedSegment = mode.rawValue; arrange() } }
    private static let barHeight: CGFloat = 40

    init(scroll: NSScrollView, preview: NSScrollView, path: String) {
        editor = scroll
        self.preview = preview
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        pathLabel.attributedStringValue = Self.crumbs(path)
        pathLabel.toolTip = path
        error.textColor = T.Colors.stateFailed.nsColor
        error.font = T.Typography.rowMeta.nsFont
        error.lineBreakMode = .byTruncatingTail
        notice.textColor = T.Colors.stateNeedsInput.nsColor
        notice.font = T.Typography.rowMeta.nsFont
        notice.lineBreakMode = .byTruncatingTail
        status.font = T.Typography.rowMeta.nsFont
        message.alignment = .center
        message.textColor = T.Colors.textSecondary.nsColor
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.animates = false
        imageView.isHidden = true
        modes.controlSize = .small
        modes.selectedSegmentBezelColor = T.Colors.rowSelected.nsColor
        modes.selectedSegment = 0
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(editor)
        split.addArrangedSubview(preview)
        for v in [split, imageView, pathLabel, status, error, notice, save, wrap, modes, message, download] { addSubview(v) }
        arrange()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// "home > me > deploy.sh": the file's name stands out.
    private static func crumbs(_ path: String) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingHead
        let parts = path.split(separator: "/").map(String.init)
        let out = NSMutableAttributedString()
        for (i, part) in parts.enumerated() {
            let last = i == parts.count - 1
            out.append(NSAttributedString(string: part, attributes: [
                .font: (last ? T.Typography.bodyEmphasis : T.Typography.body).nsFont,
                .foregroundColor: (last ? T.Colors.textPrimary : T.Colors.textTertiary).nsColor]))
            if !last {
                out.append(NSAttributedString(string: "  \u{203A}  ", attributes: [
                    .font: T.Typography.body.nsFont, .foregroundColor: T.Colors.textTertiary.nsColor]))
            }
        }
        out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: out.length))
        return out
    }

    override var acceptsFirstResponder: Bool { true }

    func show(_ state: RemoteEditor.State) {
        let text: String
        switch state {
        case .loading: text = "Loading..."
        case .loaded, .image: text = ""
        case .refused(let why): text = why
        }
        message.stringValue = text
        message.isHidden = state == .loaded || state == .image
        split.isHidden = state != .loaded
        imageView.isHidden = state != .image
        for v in [save, wrap] as [NSView] { v.isHidden = state == .image }
        modes.isHidden = state == .image || !modesAvailable
        if case .refused = state { download.isHidden = false } else { download.isHidden = true }
        needsLayout = true
    }

    private func arrange() {
        editor.isHidden = mode == .preview
        preview.isHidden = mode == .edit
        split.adjustSubviews()
        if mode == .split { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        needsLayout = true
    }

    private var arrangedWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let w = bounds.width, h = Self.barHeight
        var x = w - 10
        for v in [save, wrap, modes] as [NSControl] where !v.isHidden {
            v.sizeToFit()
            x -= v.frame.width
            v.setFrameOrigin(NSPoint(x: x, y: (h - v.frame.height) / 2))
            x -= 8
        }
        let errorWidth = error.stringValue.isEmpty ? 0 : min(error.intrinsicContentSize.width, max(0, (x - 10) * 0.6))
        error.frame = NSRect(x: x - errorWidth, y: (h - 14) / 2, width: errorWidth, height: 14)
        x -= errorWidth == 0 ? 0 : errorWidth + 8
        let noticeWidth = notice.stringValue.isEmpty ? 0 : min(notice.intrinsicContentSize.width, max(0, (x - 10) * 0.7))
        notice.frame = NSRect(x: x - noticeWidth, y: (h - 14) / 2, width: noticeWidth, height: 14)
        x -= noticeWidth == 0 ? 0 : noticeWidth + 8
        let statusWidth = status.stringValue.isEmpty ? 0 : ceil(status.intrinsicContentSize.width) + 4
        let pathWidth = max(0, min(ceil(pathLabel.attributedStringValue.size().width) + 8, x - statusWidth - 30))
        pathLabel.frame = NSRect(x: 16, y: (h - 16) / 2, width: pathWidth, height: 16)
        status.frame = NSRect(x: pathLabel.frame.maxX + 12, y: (h - 14) / 2, width: statusWidth, height: 14)
        split.frame = NSRect(x: 0, y: h, width: w, height: max(0, bounds.height - h))
        imageView.frame = split.frame.insetBy(dx: 12, dy: 12)
        if mode == .split, arrangedWidth != w { split.adjustSubviews(); split.setPosition(w / 2, ofDividerAt: 0); arrangedWidth = w }
        if !preview.isHidden, preview.frame.width != previewWidth {
            previewWidth = preview.frame.width
            onPreviewResize()
        }
        message.frame = NSRect(x: 20, y: bounds.height / 2 - 30, width: max(0, w - 40), height: 34)
        download.sizeToFit()
        download.setFrameOrigin(NSPoint(x: (w - download.frame.width) / 2, y: bounds.height / 2 + 12))
    }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.intersection(dirtyRect).fill()
        T.Colors.separator.nsColor.setFill()
        NSRect(x: 0, y: Self.barHeight - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, event.charactersIgnoringModifiers == "s",
           let first = window?.firstResponder as? NSView, first.isDescendant(of: self) {
            onSave()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Line numbers, one per line of the file (a wrapped line is numbered once).
final class LineNumberRuler: NSRulerView {
    var background: NSColor { didSet { needsDisplay = true } }
    init(textView: NSTextView, background: NSColor) {
        self.background = background
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 48
        clipsToBounds = true
    }
    required init(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        guard let text = clientView as? NSTextView, let layout = text.layoutManager, let container = text.textContainer else { return }
        let s = text.string as NSString
        let current = s.length == 0 ? 0 : s.substring(to: min(text.selectedRange().location, s.length))
            .utf16.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        func label(_ n: Int, _ rect: NSRect) {
            let str = "\(n)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: (n == current + 1 ? T.Colors.textPrimary : T.Colors.textTertiary).nsColor,
            ]
            let size = str.size(withAttributes: attrs)
            let y = convert(NSPoint(x: 0, y: rect.minY + text.textContainerOrigin.y), from: text).y
            str.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y + (rect.height - size.height) / 2), withAttributes: attrs)
        }
        let visible = layout.glyphRange(forBoundingRect: text.visibleRect, in: container)
        let chars = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        var line = 1, i = 0
        while i < s.length {
            let range = s.lineRange(for: NSRange(location: i, length: 0))
            if NSMaxRange(range) > chars.location {
                if range.location > NSMaxRange(chars) { return }
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                label(line, layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil))
            }
            line += 1
            i = NSMaxRange(range)
        }
        if s.length == 0 || s.character(at: s.length - 1) == 10 { label(line, layout.extraLineFragmentRect) }
    }
}

extension BrattyController {
    /// Double-click / Edit in Files: the file's editor tab, opened or selected.
    func openRemoteFile(_ fileSystem: any RemoteFileSystem, path: String) {
        for p in contentPanes {
            if let e = p.content as? RemoteEditor, e.path == path, e.fileSystem.displayName == fileSystem.displayName {
                return focus(p)
            }
        }
        guard let pane = model.selected?.focusedPane else { return }
        let background = pane.surface.terminalBackground ?? runtime.background ?? T.Colors.windowBackground.nsColor
        let editor = RemoteEditor(fileSystem: fileSystem, path: path, stateDir: paths.stateDir,
                                  font: editorFont(), background: background)
        guard let tab = openContentTab(editor, in: pane) else { return }
        editor.onChange = { [weak self, weak tab] in
            guard let self, let tab else { return }
            if let e = tab.content as? RemoteEditor, e.hasUnsavedChanges { e.isPreview = false }
            self.refreshPaneChrome()
            // The loading view had focus; the text takes it.
            if self.model.selected?.focusedPane === tab, self.filesPage?.hasKeyFocus != true { self.focusCurrent() }
        }
        editor.onSaved = { [weak self] in self?.filesPage?.userRefresh() }
        editor.onLink = { [weak self, weak tab] url in
            guard let self, let tab, (linkBrowser ?? .shared).handle(url, in: tab, destination: linkDestination(for: tab))
            else { return GhosttyRuntime.openURL(url) }
        }
        editor.onDownload = { [weak self] in
            guard let panel = self?.filesPage else { return }
            let name = FilesPage.uniqueName(editor.name) {
                FileManager.default.fileExists(atPath: panel.downloadsDirectory.appendingPathComponent($0).path)
            }
            panel.startDownload(fileSystem, path, to: panel.downloadsDirectory.appendingPathComponent(name),
                                replacing: false) { [weak panel] url, _ in if let url { panel?.reveal(url) } }
        }
        editor.load()
    }

    /// The terminal's font and size.
    private func editorFont() -> NSFont {
        let size = CGFloat(fontSize)
        let family = BrattyConfig.fontFamilyChain().first ?? "JetBrains Mono"
        return NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
