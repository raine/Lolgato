import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var deviceManager: ElgatoDeviceManager
    @ObservedObject var cameraMonitor: CameraMonitor
    @ObservedObject private var navigator = SettingsNavigator.shared

    var body: some View {
        TabView(selection: $navigator.tab) {
            VStack(spacing: 0) {
                ScrollView {
                    LightControlsPanel(deviceManager: deviceManager, presetShortcuts: false)
                        .padding()
                }
                Divider()
                HStack {
                    Spacer()
                    SavePresetButton(deviceManager: deviceManager)
                }
                .padding(.top, 12)
            }
            .tabItem {
                Label("Lights", systemImage: "light.panel")
            }
            .tag(SettingsTab.lights)

            PresetSettingsView(deviceManager: deviceManager)
                .tabItem {
                    Label("Presets", systemImage: "square.stack")
                }
                .tag(SettingsTab.presets)

            AutomationSettingsView(appState: appState, cameraMonitor: cameraMonitor)
                .tabItem {
                    Label("Automation", systemImage: "switch.2")
                }
                .tag(SettingsTab.automation)

            DeviceSettingsView(appState: appState, deviceManager: deviceManager)
                .tabItem {
                    Label("Devices", systemImage: "lightbulb")
                }
                .tag(SettingsTab.devices)

            KeyboardShortcutsView()
                .tabItem {
                    Label("Shortcuts", systemImage: "keyboard")
                }
                .tag(SettingsTab.shortcuts)

            GeneralSettingsView()
                .tabItem {
                    Label("General", systemImage: "gear")
                }
                .tag(SettingsTab.general)
        }
        .padding(20)
        .frame(width: 600, height: 480)
        .background { tabShortcuts }
    }

    /// ⌘1–⌘6 switch tabs, in toolbar order.
    private var tabShortcuts: some View {
        ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element) { index, tab in
            Button("") { navigator.tab = tab }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

struct GeneralSettingsView: View {
    let updateChecker = GitHubUpdateChecker()

    var body: some View {
        VStack(spacing: 20) {
            settingRow(label: "Launch:") {
                LaunchAtLogin.Toggle("Automatically at system startup")
            }

            Divider()

            settingRow(label: "Updates:") {
                Button("Check for Updates") {
                    updateChecker.checkForNewRelease { isNew, version in
                        DispatchQueue.main.async {
                            if isNew, let version {
                                updateChecker.promptForUpdate(newVersion: version)
                            } else {
                                updateChecker.promptForNoUpdate()
                            }
                        }
                    }
                }
            }

            Divider()

            settingRow(label: "Troubleshooting:") {
                Button("Export Debug Logs…") {
                    if let fileURL = writeLogsToTemp() {
                        NSWorkspace.shared.selectFile(fileURL.path, inFileViewerRootedAtPath: "")
                    }
                }
            } caption: {
                Text("Saves the app’s recent log to a file and shows it in Finder.")
            }

            Divider()

            settingRow(label: "Version:") {
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")
                    .textSelection(.enabled)
            }

            Spacer()
            Divider()
            ResetButton(action: resetToDefaults)
        }
    }

    private func resetToDefaults() {
        LaunchAtLogin.isEnabled = false
    }
}

struct KeyboardShortcutsView: View {
    @AppStorage("optionClickTogglesLights") private var optionClickTogglesLights = true

    var body: some View {
        VStack(spacing: 20) {
            settingRow(label: "Menu Bar Icon:") {
                Toggle("Option-click turns all lights on or off", isOn: $optionClickTogglesLights)
            } caption: {
                Text("A plain click still opens the panel.")
            }

            Divider()

            shortcutRow(
                label: "Toggle Lights:",
                shortcut: .toggleLights,
                caption: "Toggle lights on/off.",
            )

            shortcutRow(
                label: "Toggle Night Shift Sync:",
                shortcut: .toggleNightShiftSync,
                caption: "Toggle synchronization with macOS Night Shift.",
            )

            Divider()

            shortcutRow(
                label: "Brightness Up:",
                shortcut: .increaseBrightness,
                caption: "Increase all lights' brightness.",
            )

            shortcutRow(
                label: "Brightness Down:",
                shortcut: .decreaseBrightness,
                caption: "Decrease all lights' brightness.",
            )

            Divider()

            shortcutRow(
                label: "Cooler:",
                shortcut: .increaseTemperature,
                caption: "Make lights cooler (more blue).",
            )

            shortcutRow(
                label: "Warmer:",
                shortcut: .decreaseTemperature,
                caption: "Make lights warmer (more yellow).",
            )

            Divider()
            ResetButton(action: resetToDefaults)
        }
    }

    private func shortcutRow(label: String, shortcut: KeyboardShortcuts.Name, caption: String) -> some View {
        settingRow(label: label) {
            KeyboardShortcuts.Recorder(for: shortcut)
                .padding(.top, -1)
        } caption: {
            Text(caption)
        }
    }

    private func resetToDefaults() {
        KeyboardShortcuts.reset(.toggleLights)
        KeyboardShortcuts.reset(.increaseBrightness)
        KeyboardShortcuts.reset(.decreaseBrightness)
        KeyboardShortcuts.reset(.increaseTemperature)
        KeyboardShortcuts.reset(.decreaseTemperature)
        KeyboardShortcuts.reset(.toggleNightShiftSync)
    }
}

func settingRow(
    label: String,
    @ViewBuilder content: () -> some View,
    @ViewBuilder caption: () -> some View = { EmptyView() },
) -> some View {
    HStack(alignment: .top) {
        Text(label)
            .frame(width: 130, alignment: .trailing)
        VStack(alignment: .leading, spacing: 4) {
            content()
            caption()
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ResetButton: View {
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Restore Defaults", action: action)
        }
    }
}
