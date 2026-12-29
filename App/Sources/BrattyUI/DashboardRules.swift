import AppKit
import BrattyProjects
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

/// Which folders are searched for repositories, and what stays off the list.
struct FoldersAndRules: View {
    @Bindable var model: DashboardModel
    let addFolder: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var editing: String?
    @State private var problem: String?
    @State private var counts: [String: Int] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Folders and Rules").dashText(T.Typography.sheetTitle).accessibilityAddTraits(.isHeader)
                .padding(T.Spacing.xxl).padding(.bottom, -T.Spacing.l)
            ScrollView {
                VStack(alignment: .leading, spacing: T.Spacing.xxl) {
                    folders
                    rules
                    if !model.state.hidden.isEmpty { removed }
                }
                .padding(T.Spacing.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Hairline()
            HStack {
                Text("Nothing here deletes files.").dashText(T.Typography.rowMeta, T.Colors.textTertiary)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.dashPrimary).keyboardShortcut(.cancelAction)
            }
            .padding(T.Spacing.l)
        }
        .frame(width: 560, height: 600)
        .background(T.Colors.windowBackground.color)
        .task(id: model.state.exclude + model.state.roots + ["\(model.state.maxDepth)"]) { counts = await model.countExcluded() }
    }

    private func section(_ title: String, _ help: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: T.Spacing.m) {
            SectionTitle(text: title)
            Text(help).dashText(T.Typography.rowMeta, T.Colors.textSecondary).fixedSize(horizontal: false, vertical: true)
            content()
        }
    }

    private func line(_ text: String, note: String? = nil, @ViewBuilder _ actions: () -> some View) -> some View {
        HStack(spacing: T.Spacing.m) {
            Text(plainText(text)).dashText(T.Typography.rowSubtitle).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: T.Spacing.m)
            if let note { Text(note).dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit() }
            actions().buttonStyle(.dashSmall)
        }
        .frame(minHeight: 26)
    }

    private var folders: some View {
        section("Folders", "Bratty lists the git repositories below these.") {
            ForEach(model.state.roots, id: \.self) { root in
                line(DashPath.show(root)) { Button("Stop Watching") { Task { await model.removeRoot(root) } } }
            }
            Button("Add Folder...") { addFolder() }.buttonStyle(.dashSmall)
            Stepper(value: Binding(get: { model.state.maxDepth }, set: { model.setDepth($0); rescan() }), in: ProjectState.depths) {
                Text("Look up to \(model.state.maxDepth) \(model.state.maxDepth == 1 ? "folder" : "folders") deep").dashText(T.Typography.rowSubtitle)
            }
        }
    }

    private var rules: some View {
        section("Leave out", "A folder name (_archive, *-old), a path below a watched folder (Agentic/_archive, Web/**/old) or a regular expression between slashes (/backup|legacy/). A match leaves out the folder and everything in it.") {
            ForEach(model.state.exclude, id: \.self) { rule in
                if editing == rule {
                    field("Save") { save(replacing: rule) }
                } else {
                    line(rule, note: counts[rule].map { "\($0) \($0 == 1 ? "repo" : "repos")" }) {
                        Button("Edit") { editing = rule; draft = rule; problem = nil }
                        Button("Delete") { model.removeRule(rule); rescan() }
                    }
                }
            }
            if editing == nil { field("Add") { save(replacing: nil) } }
            if let problem { Text(problem).dashText(T.Typography.rowMeta, T.Colors.stateFailed) }
        }
    }

    private func field(_ button: String, _ submit: @escaping () -> Void) -> some View {
        HStack(spacing: T.Spacing.m) {
            TextField("Folder name, path or /pattern/", text: $draft).textFieldStyle(.plain).font(T.Typography.field.font)
                .onSubmit(submit).accessibilityLabel("Rule")
                .padding(.horizontal, T.Spacing.m).frame(height: 26).cardSurface(edge: T.Colors.border, radius: 6)
            Button(button, action: submit).buttonStyle(.dashSmall).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func save(replacing old: String?) {
        problem = model.setRule(draft, replacing: old)
        guard problem == nil else { return }
        draft = ""
        editing = nil
        rescan()
    }

    private var removed: some View {
        section("Removed from the list", "These stay on disk and stay off the list until you put them back.") {
            ForEach(model.state.hidden.sorted(), id: \.self) { path in
                line(DashPath.show(path)) { Button("Put Back") { model.setHidden([path], false); rescan() } }
            }
        }
    }

    private func rescan() { Task { await model.scan() } }
}
