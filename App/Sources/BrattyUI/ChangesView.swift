import AppKit
import BrattyProjects
import BrattyTokens
import BrattyWorkspace
import SwiftUI

private typealias T = BrattyTokens

/// The folder's repository top: the nearest parent holding `.git` (a folder, or a worktree's file).
func repositoryTop(_ directory: String) -> String? {
    var at = URL(fileURLWithPath: directory).standardizedFileURL
    while at.path != "/" {
        if FileManager.default.fileExists(atPath: at.appendingPathComponent(".git").path) { return at.path }
        at.deleteLastPathComponent()
    }
    return nil
}

/// Thin outline icon button, one gray.
struct PanelIconButton: View {
    let symbol: String
    let label: String
    var on = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(T.Typography.body.font)
                .foregroundStyle(on ? T.Colors.textPrimary.color : T.Colors.textSecondary.color)
                .frame(width: 24, height: 22)
                .background(on ? T.Colors.rowSelected.color : hovered ? T.Colors.rowHover.color : .clear,
                            in: RoundedRectangle(cornerRadius: T.Radius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct PanelHairline: View {
    var body: some View { Rectangle().fill(T.Colors.border.color).frame(height: 1) }
}

/// One side-by-side row; context sits on both sides.
struct DiffPair: Equatable {
    var left, right: DiffLine?

    static func pairs(_ lines: [DiffLine]) -> [DiffPair] {
        var out: [DiffPair] = [], removed: [DiffLine] = [], added: [DiffLine] = []
        func flush() {
            for i in 0..<max(removed.count, added.count) {
                out.append(DiffPair(left: i < removed.count ? removed[i] : nil, right: i < added.count ? added[i] : nil))
            }
            removed = []
            added = []
        }
        for line in lines {
            switch line.kind {
            case .removed: removed.append(line)
            case .added: added.append(line)
            case .context:
                flush()
                out.append(DiffPair(left: line, right: line))
            case .noNewline: break
            }
        }
        flush()
        return out
    }
}

@MainActor @Observable final class ChangesModel {
    enum Phase: Equatable { case loading, noRepo, ssh(String), ready, failed(String) }

    var phase = Phase.loading
    private(set) var root: String?
    /// The branch, upstream and commits since it: the range list.
    private(set) var range: ChangeSet?
    /// What the picked range changed.
    private(set) var files: [ChangedFile] = []
    private(set) var scope = ChangeScope.upstream
    private(set) var open: Set<String> = []
    private(set) var diffs: [String: FileDiff] = [:]
    var sideBySide = false { didSet { if sideBySide != oldValue { remember(sideBySide) } } }
    var filesShown = true
    var message = ""
    var error: String?
    /// Where the last discard put its copy.
    var backup: URL?
    @ObservationIgnored var remember: (Bool) -> Void = { _ in }
    /// The path, and the folder copies go to. False: nothing is touched.
    @ObservationIgnored var confirm: (String, URL) -> Bool = { _, _ in false }
    let backups: URL
    private let reader: ChangesReader
    private var generation = 0

    init(backups: URL, git: GitClient = GitClient()) {
        self.backups = backups
        reader = ChangesReader(git: git, backups: backups)
    }

    var canStage: Bool {
        if case .commit = scope { return false }
        return true
    }
    var canCommit: Bool {
        canStage && files.contains(where: \.staged) && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func show(directory: String?, ssh: String?) {
        let top = ssh == nil ? directory.flatMap(repositoryTop) : nil
        if top != root || ssh != nil {
            generation += 1
            root = top
            (range, files, open, diffs, scope, error, backup, message) = (nil, [], [], [:], .upstream, nil, nil, "")
            phase = ssh.map { .ssh($0) } ?? (top == nil ? .noRepo : .loading)
        }
    }

    func pick(_ new: ChangeScope) async {
        scope = new
        (open, diffs) = ([], [:])
        await reload()
    }

    func reload() async {
        guard let root else { return }
        generation += 1
        let mine = generation, scope = scope
        do {
            let range = try await reader.read(root, scope: .upstream)
            let set = scope == .upstream ? range : try await reader.read(root, scope: scope)
            var diffs: [String: FileDiff] = [:]
            for file in set.files where open.contains(file.path) {
                diffs[file.path] = try await reader.diff(root, file: file, scope: scope)
            }
            guard mine == generation else { return }
            if range != self.range { self.range = range }
            if set.files != files { files = set.files }
            if diffs != self.diffs { self.diffs = diffs }
            if phase != .ready { phase = .ready }
        } catch {
            guard mine == generation else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    func toggle(_ file: ChangedFile) async {
        if open.remove(file.path) != nil {
            diffs[file.path] = nil
        } else {
            open.insert(file.path)
            await reload()
        }
    }

    private func perform(_ work: (ChangesReader, String) async throws -> Void) async {
        guard let root else { return }
        do {
            try await work(reader, root)
            error = nil
        } catch { self.error = error.localizedDescription }
        await reload()
    }

    /// Fully staged: unstage. Anything else: stage all of it.
    func toggleStage(_ file: ChangedFile) async {
        await perform { reader, root in
            if file.staged && !file.unstaged { try await reader.unstage(root, file: file) }
            else { try await reader.stage(root, file: file) }
        }
    }

    func discard(_ file: ChangedFile) async {
        guard confirm(file.path, backups) else { return }
        await perform { reader, root in backup = try await reader.discard(root, file: file) }
    }

    func commit() async {
        guard canCommit else { return }
        let text = message
        await perform { reader, root in
            try await reader.commit(root, message: text)
            message = ""
        }
    }
}

private let diffMono = Font.system(size: T.Typography.rowMeta.size, design: .monospaced)

private func diffTint(_ kind: DiffLine.Kind?) -> Color {
    switch kind {
    case .added: T.Colors.stateDone.color.opacity(0.18)
    case .removed: T.Colors.stateFailed.color.opacity(0.18)
    default: .clear
    }
}

/// Line number and text, tinted by kind. `numbers`: both columns inline, one side by side.
private struct DiffCell: View {
    let line: DiffLine?
    let numbers: [Int?]

    var body: some View {
        HStack(alignment: .top, spacing: T.Spacing.s) {
            ForEach(numbers.indices, id: \.self) { i in
                Text(numbers[i].map(String.init) ?? "").foregroundStyle(T.Colors.textTertiary.color)
                    .frame(width: 30, alignment: .trailing).lineLimit(1)
            }
            Text(line?.text.isEmpty == false ? line!.text : " ")
                .foregroundStyle(T.Colors.textPrimary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(diffMono)
        .padding(.vertical, 1)
        .padding(.trailing, T.Spacing.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(diffTint(line?.kind))
    }
}

struct ChangesView: View {
    @Bindable var model: ChangesModel

    var body: some View {
        switch model.phase {
        case .loading: InspectorStateView(state: .loading)
        case .noRepo: calm("This folder is not in a git repository.")
        case .ssh(let host): calm("Changes are read on this Mac only. This pane is on \(host): use git there.")
        case .failed(let why): InspectorStateView(state: .failed(why))
        case .ready: ready
        }
    }

    private func calm(_ text: String) -> some View {
        InspectorNote(text).padding(T.Spacing.xl).frame(maxHeight: .infinity, alignment: .top)
    }

    private var ready: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    section
                    if model.filesShown {
                        ranges
                        PanelHairline().padding(.vertical, T.Spacing.s)
                        if model.files.isEmpty {
                            InspectorNote("Nothing changed in this range.").padding(.vertical, T.Spacing.s)
                        }
                        ForEach(model.files) { file in
                            row(file)
                            if model.open.contains(file.path) { diff(file) }
                        }
                    }
                }
                .padding(.horizontal, T.Spacing.l)
                .padding(.bottom, T.Spacing.l)
                // Lazy rows are kept by identity: inline and side by side are different lists.
                .id(model.sideBySide)
            }
            footer
        }
    }

    private var header: some View {
        HStack(spacing: T.Spacing.m) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(T.Colors.textSecondary.color)
            Group {
                Text(model.range?.branch ?? "detached").foregroundStyle(T.Colors.textPrimary.color).layoutPriority(1)
                if let upstream = model.range?.upstream {
                    Image(systemName: "arrow.right").foregroundStyle(T.Colors.textTertiary.color)
                    Text(upstream).foregroundStyle(T.Colors.textSecondary.color)
                }
            }
            .font(.system(size: T.Typography.body.size, design: .monospaced))
            .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: T.Spacing.s)
            HStack(spacing: 0) {
                PanelIconButton(symbol: "rectangle", label: "Inline diff", on: !model.sideBySide) { model.sideBySide = false }
                PanelIconButton(symbol: "rectangle.split.2x1", label: "Side by side diff", on: model.sideBySide) { model.sideBySide = true }
            }
            PanelIconButton(symbol: "arrow.clockwise", label: "Refresh changes") { _Concurrency.Task { await model.reload() } }
        }
        .font(T.Typography.body.font)
        .padding(.horizontal, T.Spacing.l)
        .frame(height: 40)
    }

    private var section: some View {
        Button { model.filesShown.toggle() } label: {
            HStack(spacing: T.Spacing.m) {
                Image(systemName: model.filesShown ? "chevron.down" : "chevron.right")
                    .font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.textSecondary.color).frame(width: 12)
                Text("Files").font(T.Typography.windowTitle.font).foregroundStyle(T.Colors.textPrimary.color)
                Text("\(model.files.count)").font(T.Typography.body.font).monospacedDigit()
                    .foregroundStyle(T.Colors.textTertiary.color)
                Spacer()
            }
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(model.filesShown ? "open" : "closed")
    }

    @ViewBuilder private var ranges: some View {
        let commits = model.range?.commits ?? []
        rangeRow("All changes", "\(commits.count) commit\(commits.count == 1 ? "" : "s")", .upstream)
        rangeRow("Uncommitted", "", .workingTree)
        ForEach(commits, id: \.hash) { commit in
            rangeRow(commit.subject, String(commit.hash.prefix(7)), .commit(commit.hash))
        }
    }

    private func rangeRow(_ title: String, _ detail: String, _ scope: ChangeScope) -> some View {
        Button { _Concurrency.Task { await model.pick(scope) } } label: {
            HStack(spacing: T.Spacing.m) {
                Text(title).font(T.Typography.body.font).foregroundStyle(T.Colors.textPrimary.color).lineLimit(1)
                Spacer(minLength: T.Spacing.m)
                Text(detail).font(T.Typography.rowMeta.font).monospacedDigit()
                    .foregroundStyle(T.Colors.textTertiary.color).fixedSize()
            }
            .padding(.horizontal, T.Spacing.m)
            .frame(height: 28)
            .background(model.scope == scope ? T.Colors.rowSelected.color : .clear,
                        in: RoundedRectangle(cornerRadius: T.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.scope == scope ? .isSelected : [])
    }

    private func row(_ file: ChangedFile) -> some View {
        ChangesFileRow(file: file, open: model.open.contains(file.path), canStage: model.canStage,
                       toggle: { _Concurrency.Task { await model.toggle(file) } },
                       stage: { _Concurrency.Task { await model.toggleStage(file) } },
                       discard: { _Concurrency.Task { await model.discard(file) } })
    }

    @ViewBuilder private func diff(_ file: ChangedFile) -> some View {
        if let diff = model.diffs[file.path] {
            if diff.conflicted { InspectorNote("Conflicted: resolve it in an editor.").padding(T.Spacing.m) }
            if diff.isBinary { InspectorNote("Binary file.").padding(T.Spacing.m) }
            else if diff.hunks.isEmpty && !diff.conflicted { InspectorNote("No text changes.").padding(T.Spacing.m) }
            ForEach(diff.hunks.indices, id: \.self) { h in
                Text(diff.hunks[h].header).font(diffMono).foregroundStyle(T.Colors.textTertiary.color).lineLimit(1)
                    .padding(.horizontal, T.Spacing.m).padding(.vertical, T.Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(T.Colors.rowHover.color)
                if model.sideBySide {
                    let pairs = DiffPair.pairs(diff.hunks[h].lines)
                    ForEach(pairs.indices, id: \.self) { i in
                        HStack(alignment: .top, spacing: 0) {
                            DiffCell(line: pairs[i].left, numbers: [pairs[i].left?.old])
                            Rectangle().fill(T.Colors.border.color).frame(width: 1)
                            DiffCell(line: pairs[i].right, numbers: [pairs[i].right?.new])
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    let lines = diff.hunks[h].lines
                    ForEach(lines.indices, id: \.self) { i in
                        DiffCell(line: lines[i], numbers: [lines[i].old, lines[i].new])
                    }
                }
            }
            if diff.truncated { InspectorNote("The diff is cut here: it is too long to show whole.").padding(T.Spacing.m) }
        }
    }

    @ViewBuilder private var footer: some View {
        if let error = model.error { note(error, T.Colors.stateFailed.color) }
        if let backup = model.backup {
            note("Discarded. Backup: \((backup.path as NSString).abbreviatingWithTildeInPath)", T.Colors.textSecondary.color)
        }
        if model.canStage && model.files.contains(where: { $0.staged || $0.unstaged }) {
            PanelHairline()
            VStack(alignment: .trailing, spacing: T.Spacing.m) {
                TextField("Commit message", text: $model.message, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(T.Typography.body.font)
                    .foregroundStyle(T.Colors.textPrimary.color)
                    .lineLimit(2...5)
                    .padding(T.Spacing.m)
                    .modifier(InspectorCard())
                Button { _Concurrency.Task { await model.commit() } } label: {
                    Text("Commit staged")
                        .font(T.Typography.bodyEmphasis.font)
                        .foregroundStyle(model.canCommit ? T.Colors.onAccent.color : T.Colors.textTertiary.color)
                        .padding(.horizontal, T.Spacing.l)
                        .frame(height: 24)
                        .background(model.canCommit ? T.Colors.accent.color : T.Colors.rowSelected.color,
                                    in: RoundedRectangle(cornerRadius: T.Radius.control))
                }
                .buttonStyle(.plain)
                .disabled(!model.canCommit)
            }
            .padding(T.Spacing.l)
        }
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(T.Typography.rowMeta.font).foregroundStyle(color).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, T.Spacing.l).padding(.vertical, T.Spacing.s)
    }
}

private struct ChangesFileRow: View {
    let file: ChangedFile
    let open, canStage: Bool
    let toggle, stage, discard: () -> Void
    @State private var hovered = false

    private var dirty: Bool { canStage && (file.staged || file.unstaged) }
    private var letter: (String, Color) {
        switch file.kind {
        case .added, .untracked: ("A", T.Colors.stateDone.color)
        case .deleted: ("D", T.Colors.stateFailed.color)
        case .renamed: ("R", T.Colors.textSecondary.color)
        case .conflicted: ("U", T.Colors.stateFailed.color)
        default: ("M", T.Colors.stateNeedsInput.color)
        }
    }

    var body: some View {
        let name = (file.path as NSString).lastPathComponent
        let folder = (file.path as NSString).deletingLastPathComponent
        HStack(spacing: T.Spacing.m) {
            Button(action: toggle) {
                HStack(spacing: T.Spacing.m) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.textTertiary.color).frame(width: 12)
                    Text(letter.0).font(diffMono).foregroundStyle(letter.1).frame(width: 10)
                    (Text(name).foregroundStyle(T.Colors.textPrimary.color)
                        + Text(folder.isEmpty ? "" : "  " + folder).foregroundStyle(T.Colors.textTertiary.color))
                        .font(T.Typography.body.font).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: T.Spacing.s)
                    if file.isBinary {
                        Text("binary").foregroundStyle(T.Colors.textTertiary.color)
                    } else {
                        Text("+\(file.added ?? 0)").foregroundStyle(T.Colors.stateDone.color)
                        Text("-\(file.removed ?? 0)").foregroundStyle(T.Colors.stateFailed.color)
                    }
                }
                .font(T.Typography.rowMeta.font).monospacedDigit()
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(file.oldPath.map { "\($0) -> \(file.path)" } ?? file.path)
            if dirty {
                if hovered || open {
                    PanelIconButton(symbol: "arrow.uturn.backward", label: "Discard changes to \(name)", action: discard)
                }
                PanelIconButton(symbol: !file.staged ? "square" : file.unstaged ? "minus.square" : "checkmark.square",
                                label: (file.staged && !file.unstaged ? "Unstage " : "Stage ") + name, action: stage)
            }
        }
        .padding(.horizontal, T.Spacing.xs)
        .frame(height: 28)
        .background(hovered ? T.Colors.rowHover.color : .clear, in: RoundedRectangle(cornerRadius: T.Radius.control))
        .onHover { hovered = $0 }
        .contextMenu {
            if dirty {
                Button(file.staged && !file.unstaged ? "Unstage" : "Stage", action: stage)
                Button("Discard Changes...", action: discard)
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
    }
}

/// The `.changes` page: follows the focused pane's folder and rereads while shown.
@MainActor final class ChangesPage: SidePanelPage {
    let model: ChangesModel
    let view: NSView
    private var timer: Timer?
    private var reading = false

    static func register() {
        SidePanelPages.make[.changes] = { ChangesPage(controller: $0) }
    }

    init(controller: BrattyController) {
        let model = ChangesModel(backups: controller.paths.stateDir.appendingPathComponent("discarded", isDirectory: true))
        model.sideBySide = controller.defaults.bool(forKey: "changesSideBySide")
        model.remember = { [weak controller] in controller?.defaults.set($0, forKey: "changesSideBySide") }
        model.confirm = { [weak controller] path, backups in
            guard controller?.headless == false else { return false }
            let alert = NSAlert()
            alert.messageText = "Discard changes to \((path as NSString).lastPathComponent)?"
            alert.informativeText = "\(path) goes back to how the last commit has it. A copy of what is there now is saved first, in a new folder under \((backups.path as NSString).abbreviatingWithTildeInPath)."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard").hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }
        self.model = model
        let host = NSHostingView(rootView: ChangesView(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        view = host
    }

    func follow(_ context: SidePanelContext) {
        model.show(directory: context.directory, ssh: context.ssh?.destination)
        if timer != nil { refresh() }
    }

    func setShown(_ shown: Bool) {
        timer?.invalidate()
        timer = nil
        guard shown else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        guard !reading else { return }
        reading = true
        _Concurrency.Task { [weak self] in
            await self?.model.reload()
            self?.reading = false
        }
    }
}
