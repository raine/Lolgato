import SwiftUI

struct LolgatoMenu: View {
    @ObservedObject var appState: AppState
    @ObservedObject var deviceManager: ElgatoDeviceManager
    let closePanel: () -> Void
    let updateChecker = GitHubUpdateChecker()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LightControlsPanel(deviceManager: deviceManager, onAddPreset: {
                closePanel()
                SettingsNavigator.shared.openToSavePreset()
            })
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().padding(.horizontal, 10)

            VStack(alignment: .leading, spacing: 0) {
                Button {
                    closePanel()
                    openSettingsWindow()
                } label: {
                    MenuRowLabel("Settings…", shortcut: "⌘,")
                }
                .buttonStyle(MenuRowStyle())
                .keyboardShortcut(",", modifiers: .command)
                Button(action: checkForUpdates) { MenuRowLabel("Check for Updates…") }
                    .buttonStyle(MenuRowStyle())
                Divider().padding(.horizontal, 4).padding(.vertical, 4)
                Button { NSApplication.shared.terminate(nil) } label: {
                    MenuRowLabel("Quit Lolgato", shortcut: "⌘Q")
                }
                .buttonStyle(MenuRowStyle())
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(6)
        }
        .frame(width: 300)
        .onExitCommand { closePanel() }
    }

    func checkForUpdates() {
        updateChecker.checkForNewRelease { isNewVersionAvailable, latestVersion in
            DispatchQueue.main.async {
                if isNewVersionAvailable, let version = latestVersion {
                    updateChecker.promptForUpdate(newVersion: version)
                } else {
                    updateChecker.promptForNoUpdate()
                }
            }
        }
    }
}

/// A row label shaped like a native menu item, with an optional shortcut hint.
private struct MenuRowLabel: View {
    let title: String
    var shortcut: String?

    init(_ title: String, shortcut: String? = nil) {
        self.title = title
        self.shortcut = shortcut
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let shortcut {
                Text(shortcut).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Highlights the row on hover, like an item in a native menu.
private struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuRow(configuration: configuration)
    }

    private struct MenuRow: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isFocused) private var focused
        private var highlighted: Bool {
            hovering || focused
        }

        var body: some View {
            configuration.label
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(highlighted ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(highlighted ? Color.accentColor : Color.clear),
                )
                .focusEffectDisabled()
                .onHover { hovering = $0 }
        }
    }
}
