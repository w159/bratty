import AppKit
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

/// Every step of the session on one line down the left, newest at the bottom.
public struct SessionStepsView: View {
    let model: InspectorModel
    @State private var hidden: Set<StepItem.Kind> = []
    @State private var open: Set<String> = []
    @State private var atEnd = true

    public init(model: InspectorModel) { self.model = model }

    public static func visible(_ steps: [StepItem], hidden: Set<StepItem.Kind>) -> [StepItem] {
        hidden.isEmpty ? steps : steps.filter { !hidden.contains($0.kind) }
    }

    public var body: some View {
        if model.state != .ready {
            InspectorStateView(state: model.state)
        } else {
            VStack(spacing: 0) {
                filterBar
                if model.steps.isEmpty {
                    InspectorNote("No steps yet. They appear here as the agent works.").padding(T.Spacing.l)
                    Spacer()
                } else {
                    list
                }
            }
        }
    }

    private var filterBar: some View {
        HStack {
            Text(model.steps.count == 1 ? "1 step" : "\(model.steps.count) steps")
                .font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.textSecondary.color)
            Spacer()
            Menu {
                ForEach(StepItem.Kind.allCases, id: \.self) { kind in
                    Toggle(kind.title, isOn: Binding(
                        get: { !hidden.contains(kind) },
                        set: { if $0 { hidden.remove(kind) } else { hidden.insert(kind) } }))
                }
                Divider()
                Button("Show All") { hidden = [] }
            } label: {
                Label(hidden.isEmpty ? "All kinds" : "Filtered", systemImage: "line.3.horizontal.decrease")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(T.Typography.rowMeta.font)
        }
        .padding(.horizontal, T.Spacing.l)
        .padding(.vertical, T.Spacing.xs)
    }

    private var list: some View {
        let steps = Self.visible(model.steps, hidden: hidden)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(steps) { step in
                        row(step, last: step.id == steps.last?.id).id(step.id)
                    }
                }
                .padding(.horizontal, T.Spacing.l)
                .padding(.vertical, T.Spacing.m)
            }
            // Live: stays at the end unless the reader scrolled up.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.y + $0.containerSize.height >= $0.contentSize.height - 40
            } action: { _, now in atEnd = now }
            .onChange(of: model.steps.last?.id) {
                if atEnd, let id = steps.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func row(_ step: StepItem, last: Bool) -> some View {
        let isOpen = open.contains(step.id)
        return HStack(alignment: .top, spacing: T.Spacing.m) {
            VStack(spacing: T.Spacing.xs) {
                Image(systemName: step.failed ? "xmark.octagon" : step.kind.symbol)
                    .font(T.Typography.body.font)
                    .foregroundStyle(step.failed ? T.Colors.stateFailed.color : T.Colors.textSecondary.color)
                    .frame(width: 18, height: 17)
                Rectangle().fill(last && !isOpen ? .clear : T.Colors.border.color).frame(width: 2)
            }
            VStack(alignment: .leading, spacing: T.Spacing.xxs) {
                Button {
                    if isOpen { open.remove(step.id) } else {
                        open.insert(step.id)
                        model.open(step: step.id)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: T.Spacing.xxs) {
                        HStack(spacing: T.Spacing.m) {
                            Text(step.title).font(T.Typography.windowTitle.font)
                                .foregroundStyle(T.Colors.textPrimary.color).lineLimit(1)
                            Spacer(minLength: T.Spacing.m)
                            Text(InspectorFormat.duration(step.duration))
                                .font(T.Typography.rowMeta.font).monospacedDigit()
                                .foregroundStyle(T.Colors.textSecondary.color).fixedSize()
                            Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                                .font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.textSecondary.color)
                        }
                        Text(step.detail.isEmpty ? " " : step.detail)
                            .font(T.Typography.body.font).foregroundStyle(T.Colors.textSecondary.color)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if isOpen { expanded(step) }
            }
            .padding(.bottom, T.Spacing.l)
        }
        .contextMenu {
            if let turn = step.turn, let jump = model.jump {
                Button("Show in Terminal") { jump(turn) }
            }
            Button("Copy Input") { copy(step.input) }
            Button("Copy Output") { copy(step.output) }
        }
    }

    @ViewBuilder private func expanded(_ step: StepItem) -> some View {
        VStack(alignment: .leading, spacing: T.Spacing.s) {
            if let turn = step.turn, let jump = model.jump {
                Button("Show in Terminal") { jump(turn) }
                    .buttonStyle(.plain).font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.accent.color)
            }
            ForEach([("Input", step.input), ("Output", step.output)].filter { !$0.1.isEmpty }, id: \.0) { part in
                Text(part.0).font(T.Typography.sectionHeader.font).foregroundStyle(T.Colors.textSecondary.color)
                InspectorCode(text: part.1).padding(T.Spacing.m).modifier(InspectorCard())
            }
            if step.input.isEmpty && step.output.isEmpty { InspectorNote("Nothing more is recorded for this step.") }
        }
        .padding(.top, T.Spacing.xs)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
