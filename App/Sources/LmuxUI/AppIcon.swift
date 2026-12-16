import AppKit
import LmuxTokens
import SwiftUI

/// The app icon choices. Their 512px PNGs are built by `assets/make-icns.sh` into `assets/icons/`
/// and bundled as `Resources/icons/`. The default is also the bundle's AppIcon.icns, so choosing
/// it just drops the runtime override. The bundle on disk is never touched (signature).
public enum AppIcons {
    public static let all: [(id: String, name: String)] = [
        ("purple", "Dark Purple"), ("classic", "Classic"), ("graphite", "Graphite"),
        ("midnight", "Midnight"), ("forest", "Forest"), ("ember", "Ember"),
    ]
    public static let defaultID = "purple"
    /// Tests point this at `assets/icons`.
    nonisolated(unsafe) static var directory = Bundle.main.resourceURL?.appendingPathComponent("icons")

    static func image(_ id: String) -> NSImage? {
        directory.flatMap { NSImage(contentsOf: $0.appendingPathComponent("\(id).png")) }
    }
}

extension LmuxController {
    public func setAppIcon(_ id: String) {
        settings.appIcon = id
        applyAppIcon()
    }

    /// At launch and on change. nil = the bundle's own icon.
    func applyAppIcon() {
        let id = settings.appIcon
        applyIconImage(id == AppIcons.defaultID ? nil : AppIcons.image(id))
    }
}

/// Settings ▸ Appearance ▸ App Icon: a 3 by 2 grid.
struct AppIconSection: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 12), count: 3), spacing: 12) {
                ForEach(AppIcons.all, id: \.id) { icon in
                    AppIconTile(id: icon.id, name: icon.name, selected: model.appIcon == icon.id) {
                        model.chooseAppIcon(icon.id)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
        } header: {
            Text("App Icon")
        } footer: {
            Text("Changes the Dock icon while lmux is running. Finder and a quit lmux show the default icon.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

private struct AppIconTile: View {
    let id: String
    let name: String
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if let image = AppIcons.image(id) {
                        Image(nsImage: image).resizable().interpolation(.high)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 56, height: 56)
                .padding(3)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(selected ? LmuxTokens.Colors.accent.color : Color.primary.opacity(hover ? 0.25 : 0),
                                      lineWidth: selected ? 2 : 1))
                Text(name)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(name) app icon")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
