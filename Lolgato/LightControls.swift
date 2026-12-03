import Network
import SwiftUI

/// Power, brightness and color temperature for every managed light, with
/// controls that move all lights together when there is more than one.
///
/// Every control changes the lights' published values first, so all the
/// controls on screen move together at once, then sends the change. While a
/// slider is dragged, each light gets the newest value as soon as it has
/// answered the previous one.
struct LightControlsPanel: View {
    @ObservedObject var deviceManager: ElgatoDeviceManager
    /// Shows a + beside "Presets" that runs this (the menu bar panel opens
    /// Settings to save one). Nil in Settings, which has its own button.
    var onAddPreset: (() -> Void)?
    /// ⌘1–⌘9 apply presets in the menu bar panel. Settings turns this off
    /// because there those keys switch tabs.
    var presetShortcuts = true
    @StateObject private var senders = LightSenders()

    private var lights: [ElgatoDevice] {
        deviceManager.devices
            .filter { $0.isManaged && !$0.macAddress.isEmpty }
            .sorted { $0.order < $1.order }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if lights.isEmpty {
                Text("No lights found")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if lights.count > 1 {
                    AllLightsRow(deviceManager: deviceManager, lights: lights, senders: senders)
                }
                PresetsRow(deviceManager: deviceManager, lights: lights, senders: senders, onAdd: onAddPreset,
                           shortcuts: presetShortcuts)
                Divider()
                ForEach(lights, id: \.id) { light in
                    LightRow(light: light, senders: senders) { newName in
                        Task { await deviceManager.rename(light, to: newName) }
                    }
                }
            }
        }
        .task { await deviceManager.refreshAllLights() }
    }
}

/// One sender per light, so each light gets only its newest value and a slow
/// light never holds up the others.
@MainActor
final class LightSenders: ObservableObject {
    private var senders: [String: LatestValueSender] = [:]

    func send(to light: ElgatoDevice, on: Bool? = nil, brightness: Int? = nil, kelvin: Int? = nil) {
        let key = light.endpoint.debugDescription
        let sender = senders[key] ?? LatestValueSender()
        senders[key] = sender
        sender.send(on: on, brightness: brightness, kelvin: kelvin, to: light)
    }
}

/// Keeps one request in flight per light. Values that arrive meanwhile are
/// merged, and only the newest of each is sent next.
@MainActor
final class LatestValueSender {
    private var on: Bool?
    private var brightness: Int?
    private var kelvin: Int?
    private var running = false

    func send(on: Bool?, brightness: Int?, kelvin: Int?, to light: ElgatoDevice) {
        if let on {
            self.on = on
        }
        if let brightness {
            self.brightness = brightness
        }
        if let kelvin {
            self.kelvin = kelvin
        }
        guard !running else { return }
        running = true
        Task { @MainActor in
            while self.on != nil || self.brightness != nil || self.kelvin != nil {
                let (on, brightness, kelvin) = (self.on, self.brightness, self.kelvin)
                self.on = nil
                self.brightness = nil
                self.kelvin = nil
                try? await light.apply(on: on, brightness: brightness, kelvin: kelvin)
            }
            running = false
        }
    }
}

/// Controls for every light at once. When the lights differ, a slider stays
/// where it was and reads "Mixed", as Mac inspectors do; moving it sets every
/// light to that value.
private struct AllLightsRow: View {
    @ObservedObject var deviceManager: ElgatoDeviceManager
    let lights: [ElgatoDevice]
    @ObservedObject var senders: LightSenders
    @State private var brightnessWhenMixed: Double = 50
    @State private var temperatureWhenMixed: Double = 4500

    private func shared(_ value: (ElgatoDevice) -> Int) -> Double? {
        let values = Set(lights.map(value))
        return values.count == 1 ? values.first.map(Double.init) : nil
    }

    var body: some View {
        let brightness = shared(\.brightness)
        let temperature = shared(\.temperature)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("All Lights").font(.headline)
                Spacer()
                Toggle("Turn All Lights On", isOn: Binding(
                    get: { lights.contains { $0.isOn } },
                    set: { on in
                        for light in lights {
                            light.isOn = on
                            senders.send(to: light, on: on)
                        }
                    },
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("All Lights")
            }
            BrightnessSlider(name: "All Lights", isMixed: brightness == nil, value: Binding(
                get: { brightness ?? brightnessWhenMixed },
                set: { new in
                    brightnessWhenMixed = new
                    for light in lights {
                        light.brightness = Int(new)
                        senders.send(to: light, brightness: Int(new))
                    }
                },
            ))
            TemperatureSlider(name: "All Lights", isMixed: temperature == nil, value: Binding(
                get: { temperature ?? temperatureWhenMixed },
                set: { new in
                    temperatureWhenMixed = new
                    for light in lights {
                        light.temperature = Int(new)
                        senders.send(to: light, kelvin: Int(new))
                    }
                },
            ))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("All Lights")
        .onChange(of: brightness) { old, new in
            // When the lights split apart, hold the slider where they last agreed.
            if new == nil, let old {
                brightnessWhenMixed = old
            }
        }
        .onChange(of: temperature) { old, new in
            if new == nil, let old {
                temperatureWhenMixed = old
            }
        }
        .onAppear {
            brightnessWhenMixed = Double(lights.map(\.brightness).max() ?? 50)
            temperatureWhenMixed = Double(lights.map(\.temperature).max() ?? 4500)
        }
    }
}

struct LightRow: View {
    @ObservedObject var light: ElgatoDevice
    @ObservedObject var senders: LightSenders
    /// Saves a new name to the light (right-click the name > Rename…).
    var onRename: ((String) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRenaming = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(light.name).font(.subheadline.weight(.medium))
                    .contextMenu {
                        if onRename != nil {
                            Button("Rename…") {
                                newName = light.displayName ?? ""
                                isRenaming = true
                            }
                        }
                    }
                    .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Rename Light").font(.headline)
                            TextField("Name", text: $newName, prompt: Text(light.productName))
                                .frame(width: 200)
                                .onSubmit(commitRename)
                            HStack {
                                Spacer()
                                Button("Cancel") { isRenaming = false }
                                    .keyboardShortcut(.cancelAction)
                                Button("Rename", action: commitRename)
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                        .padding()
                    }
                if !light.isOnline {
                    Text("Offline").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(light.name, isOn: Binding(
                    get: { light.isOn },
                    set: { on in
                        light.isOn = on
                        senders.send(to: light, on: on)
                    },
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(light.name)
            }
            BrightnessSlider(name: light.name, value: Binding(
                get: { Double(light.brightness) },
                set: { new in
                    light.brightness = Int(new)
                    senders.send(to: light, brightness: Int(new))
                },
            ))
            TemperatureSlider(name: light.name, value: Binding(
                get: { Double(light.temperature) },
                set: { new in
                    light.temperature = Int(new)
                    senders.send(to: light, kelvin: Int(new))
                },
            ))
        }
        .disabled(!light.isOnline)
        .opacity(light.isOn ? 1 : 0.6)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: light.isOn)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(light.isOnline ? light.name : "\(light.name), offline")
    }

    private func commitRename() {
        isRenaming = false
        onRename?(newName)
    }
}

private struct BrightnessSlider: View {
    let name: String
    var isMixed = false
    @Binding var value: Double
    @State private var hovering = false
    private let range = 2.0 ... 100.0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.min").foregroundStyle(.secondary).frame(width: 16)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { value = $0.rounded() }), in: range)
                .opacity(isMixed && !hovering ? 0.4 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .help(isMixed ? "The lights differ. Drag to set them all to the same value." : "")
                .accessibilityLabel("Brightness, \(name)")
                .accessibilityValue(isMixed ? "mixed" : "\(Int(value)) percent")
                .accessibilityAdjustableAction { direction in
                    adjust(direction == .increment ? 5 : -5)
                }
                .onKeyPress(.upArrow) { adjust(5); return .handled }
                .onKeyPress(.downArrow) { adjust(-5); return .handled }
            Text(isMixed ? "Mixed" : "\(Int(value))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .font(.caption)
    }

    private func adjust(_ step: Double) {
        value = min(max(value + step, range.lowerBound), range.upperBound)
    }
}

private struct TemperatureSlider: View {
    let name: String
    var isMixed = false
    @Binding var value: Double
    @State private var hovering = false
    private let range = 2900.0 ... 7000.0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "flame").foregroundStyle(.orange).frame(width: 16)
                .help("Warmer to the left, cooler to the right")
                .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: { value = ($0 / 100).rounded() * 100 }), in: range)
                .opacity(isMixed && !hovering ? 0.4 : 1)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .help(isMixed ? "The lights differ. Drag to set them all to the same value." : "")
                .accessibilityLabel("Color temperature, \(name)")
                .accessibilityValue(isMixed ? "mixed" : "\(Int(value)) kelvin, \(description)")
                .accessibilityAdjustableAction { direction in
                    adjust(direction == .increment ? 200 : -200)
                }
                .onKeyPress(.upArrow) { adjust(200); return .handled }
                .onKeyPress(.downArrow) { adjust(-200); return .handled }
            Text(isMixed ? "Mixed" : "\(Int((value / 100).rounded()) * 100)K")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .font(.caption)
    }

    private var description: String {
        switch value {
        case ..<3800: "warm"
        case ..<5500: "neutral"
        default: "cool"
        }
    }

    private func adjust(_ step: Double) {
        value = min(max(value + step, range.lowerBound), range.upperBound)
    }
}

// MARK: - Presets

/// One light's saved look.
struct LightSetting: Codable, Equatable {
    var on: Bool
    var brightness: Int
    var kelvin: Int
}

/// A named look for the lights, keyed by each light's MAC address so it
/// survives IP changes. Applying it changes only the lights it lists.
struct LightPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var settings: [String: LightSetting]
}

/// The saved presets, shared by the menu bar panel and Settings.
@MainActor
final class PresetStore: ObservableObject {
    static let shared = PresetStore()
    private static let key = "lightPresets"

    @Published private(set) var presets: [LightPreset] = []
    /// The preset just updated, shown with a brief "Updated" confirmation.
    @Published private(set) var recentlyUpdated: LightPreset.ID?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([LightPreset].self, from: data)
        {
            presets = saved
        }
    }

    func add(named name: String, from lights: [ElgatoDevice]) {
        presets.append(LightPreset(name: name, settings: Self.snapshot(lights)))
        save()
    }

    func update(_ preset: LightPreset, from lights: [ElgatoDevice]) {
        guard let i = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[i].settings = Self.snapshot(lights)
        save()
        recentlyUpdated = preset.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if self.recentlyUpdated == preset.id {
                self.recentlyUpdated = nil
            }
        }
    }

    func rename(_ preset: LightPreset, to name: String) {
        guard let i = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[i].name = name
        save()
    }

    func delete(_ preset: LightPreset) {
        presets.removeAll { $0.id == preset.id }
        save()
    }

    func duplicate(_ preset: LightPreset) {
        guard let i = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets.insert(LightPreset(name: "\(preset.name) Copy", settings: preset.settings), at: i + 1)
        save()
    }

    /// Moves a preset one place left (-1) or right (+1).
    func move(_ preset: LightPreset, by offset: Int) {
        guard let i = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        let target = i + offset
        guard presets.indices.contains(target) else { return }
        presets.swapAt(i, target)
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        presets.move(fromOffsets: source, toOffset: destination)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static func snapshot(_ lights: [ElgatoDevice]) -> [String: LightSetting] {
        var settings: [String: LightSetting] = [:]
        for light in lights where !light.macAddress.isEmpty {
            settings[light.macAddress] = LightSetting(on: light.isOn, brightness: light.brightness, kelvin: light.temperature)
        }
        return settings
    }
}

/// Buttons that apply saved presets, with ⌘1–⌘9 for the first nine.
/// Presets are saved and edited in Settings → Presets.
struct PresetsRow: View {
    /// Observed so the buttons redraw, and the active preset is re-checked,
    /// whenever any light changes; the `lights` array itself stays the same.
    @ObservedObject var deviceManager: ElgatoDeviceManager
    let lights: [ElgatoDevice]
    @ObservedObject var senders: LightSenders
    var onAdd: (() -> Void)?
    var shortcuts = true
    @ObservedObject private var store = PresetStore.shared
    /// While Command is held, each preset shows its shortcut, as Safari does for tabs.
    @State private var isCommandHeld = false
    @State private var flagsMonitor: Any?

    var body: some View {
        if !store.presets.isEmpty || onAdd != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Presets")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Spacer()
                    if let onAdd {
                        Button(action: onAdd) {
                            Image(systemName: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Save as Preset…")
                        .accessibilityLabel("Save as Preset")
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(Array(store.presets.enumerated()), id: \.element.id) { index, preset in
                        presetButton(preset, index: index)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Presets")
            .onAppear {
                guard shortcuts else { return }
                flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                    isCommandHeld = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                    return event
                }
            }
            .onDisappear {
                if let flagsMonitor {
                    NSEvent.removeMonitor(flagsMonitor)
                }
                flagsMonitor = nil
                isCommandHeld = false
            }
        }
    }

    /// True when every light in the preset is in the preset's state: same
    /// on/off status and, if on, the same brightness and warmth (warmth is
    /// stored in 100 K steps, so allow for rounding).
    static func matches(_ preset: LightPreset, _ lights: [ElgatoDevice]) -> Bool {
        let covered = lights.filter { preset.settings[$0.macAddress] != nil }
        guard !covered.isEmpty else { return false }
        return covered.allSatisfy { light in
            guard let setting = preset.settings[light.macAddress], light.isOn == setting.on else { return false }
            guard setting.on else { return true }
            return light.brightness == setting.brightness && abs(light.temperature - setting.kelvin) <= 50
        }
    }

    private func presetButton(_ preset: LightPreset, index: Int) -> some View {
        PresetButton(preset: preset, index: index, count: store.presets.count, hasShortcut: shortcuts,
                     showsShortcut: isCommandHeld,
                     isActive: Self.matches(preset, lights), lights: lights, senders: senders)
    }
}

/// Settings tab for managing presets: save the current look, rename in
/// place, update, reorder by dragging, and delete.
struct PresetSettingsView: View {
    @ObservedObject var deviceManager: ElgatoDeviceManager
    @ObservedObject private var store = PresetStore.shared
    @State private var selection: LightPreset.ID?
    @State private var confirmDelete: LightPreset?
    @State private var renaming: LightPreset.ID?

    private var lights: [ElgatoDevice] {
        deviceManager.devices.filter { $0.isManaged && !$0.macAddress.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                SavePresetButton(deviceManager: deviceManager)
            }
            Text("A preset remembers each light’s on/off status, brightness and warmth. Click a preset in the menu bar to switch to it, or press ⌘1–⌘9 while the menu is open.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List(selection: $selection) {
                ForEach(store.presets) { preset in
                    PresetListRow(preset: preset, lights: lights, store: store, isRenaming: renaming == preset.id)
                        .tag(preset.id)
                        .contextMenu {
                            let index = store.presets.firstIndex(of: preset) ?? 0
                            PresetMenuItems(preset: preset, index: index, count: store.presets.count,
                                            apply: { Task { await deviceManager.apply(preset) } },
                                            rename: {
                                                selection = preset.id
                                                renaming = nil
                                                DispatchQueue.main.async { renaming = preset.id }
                                            },
                                            delete: { confirmDelete = preset },
                                            showsEditPresets: false, lights: lights)
                        }
                }
                .onMove { store.move(from: $0, to: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if store.presets.isEmpty {
                    Text("No presets yet").foregroundStyle(.secondary)
                }
            }
            .onDeleteCommand {
                if let preset = store.presets.first(where: { $0.id == selection }) {
                    confirmDelete = preset
                }
            }

            HStack {
                Button("Update with Current Lights") {
                    if let preset = store.presets.first(where: { $0.id == selection }) {
                        store.update(preset, from: lights)
                    }
                }
                Button("Delete…", role: .destructive) {
                    confirmDelete = store.presets.first { $0.id == selection }
                }
                Spacer()
            }
            .disabled(selection == nil)
        }
        .padding()
        .confirmationDialog(
            "Delete “\(confirmDelete?.name ?? "")”?",
            isPresented: Binding(get: { confirmDelete != nil }, set: {
                if !$0 {
                    confirmDelete = nil
                }
            }),
        ) {
            Button("Delete", role: .destructive) {
                if let preset = confirmDelete {
                    store.delete(preset)
                }
                confirmDelete = nil
            }
        }
    }
}

private struct PresetListRow: View {
    let preset: LightPreset
    let lights: [ElgatoDevice]
    @ObservedObject var store: PresetStore
    var isRenaming = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    private var summary: String {
        lights.compactMap { light -> String? in
            guard let s = preset.settings[light.macAddress] else { return nil }
            return s.on ? "\(light.name): \(s.brightness)%, \((s.kelvin + 50) / 100 * 100)K" : "\(light.name): off"
        }
        .joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(.body.weight(.medium))
                .onSubmit { commit() }
                .focused($nameFocused)
                .accessibilityLabel("Preset name")
            if store.recentlyUpdated == preset.id {
                Label("Updated", systemImage: "checkmark")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                Text(summary.isEmpty ? "No current lights in this preset" : summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .onAppear { name = preset.name }
        .onChange(of: isRenaming) {
            _, now in if now {
                nameFocused = true
            }
        }
        .onChange(of: preset.name) { _, new in name = new }
        .onDisappear { commit() }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            name = preset.name
        } else if trimmed != preset.name {
            store.rename(preset, to: trimmed)
        }
    }
}

/// "Save Preset…": asks for a name, then saves the lights' current look.
struct SavePresetButton: View {
    @ObservedObject var deviceManager: ElgatoDeviceManager
    @ObservedObject private var store = PresetStore.shared
    @State private var isNaming = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @ObservedObject private var navigator = SettingsNavigator.shared

    private var lights: [ElgatoDevice] {
        deviceManager.devices.filter { $0.isManaged && !$0.macAddress.isEmpty }
    }

    /// Used when the name is left empty, and shown as the field's placeholder.
    private var defaultName: String {
        "Preset \(store.presets.count + 1)"
    }

    var body: some View {
        Button("Save as Preset…") {
            name = ""
            isNaming = true
        }
        .disabled(lights.isEmpty)
        .help("Save each light’s on/off status, brightness and warmth as a preset")
        .onAppear(perform: openIfRequested)
        .onChange(of: navigator.saveRequested) { _, _ in openIfRequested() }
        .popover(isPresented: $isNaming, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("New Preset").font(.headline)
                TextField(defaultName, text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityLabel("Preset name")
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { isNaming = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
            .onAppear { nameFocused = true }
        }
    }

    /// Opens the naming popover when the menu bar panel's + asked for it.
    /// Waits a moment so the Settings window is on screen first.
    private func openIfRequested() {
        guard navigator.saveRequested else { return }
        navigator.saveRequested = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            name = ""
            isNaming = true
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        store.add(named: trimmed.isEmpty ? defaultName : trimmed, from: lights)
        isNaming = false
    }
}

/// What to do when Night Shift turns on or off: a preset's ID, `doNothing`,
/// or empty for the default (on: match the screen's warmth; off: restore the
/// lights' previous settings).
enum NightShiftPresetKeys {
    static let night = "nightShiftNightPresetID"
    static let day = "nightShiftDayPresetID"
    static let doNothing = "doNothing"
}

/// The lights' settings from just before Night Shift turned on, restored when
/// it turns off. Kept in UserDefaults so it survives a restart overnight.
enum NightShiftSnapshot {
    private static let key = "nightShiftSnapshot"

    @MainActor
    static func save(_ lights: [ElgatoDevice]) {
        let snapshot = LightPreset(name: "Before Night Shift", settings: PresetStore.snapshot(lights))
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func load() -> LightPreset? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LightPreset.self, from: data)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

@MainActor
extension ElgatoDeviceManager {
    /// Applies a preset to the lights it lists and returns once each has answered.
    func apply(_ preset: LightPreset) async {
        let targets = devices.filter { $0.isManaged && preset.settings[$0.macAddress] != nil }
        for light in targets {
            guard let setting = preset.settings[light.macAddress] else { continue }
            light.isOn = setting.on
            light.brightness = setting.brightness
            light.temperature = setting.kelvin
        }
        await withTaskGroup(of: Void.self) { group in
            for light in targets {
                guard let setting = preset.settings[light.macAddress] else { continue }
                group.addTask {
                    try? await light.apply(on: setting.on, brightness: setting.brightness, kelvin: setting.kelvin)
                }
            }
        }
    }
}

/// The two Night Shift menus shown under "Sync with Night Shift".
struct NightShiftPresetPickers: View {
    @AppStorage(NightShiftPresetKeys.night) private var nightChoice = ""
    @AppStorage(NightShiftPresetKeys.day) private var dayChoice = ""
    @ObservedObject private var store = PresetStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("When Night Shift turns on:", selection: $nightChoice) {
                Text("Match Screen Warmth").tag("")
                Text("Do Nothing").tag(NightShiftPresetKeys.doNothing)
                presetItems
            }
            .fixedSize()
            Picker("When Night Shift turns off:", selection: $dayChoice) {
                Text("Restore Previous Settings").tag("")
                Text("Do Nothing").tag(NightShiftPresetKeys.doNothing)
                presetItems
            }
            .fixedSize()
            Text("“Restore Previous Settings” puts each light back the way it was before Night Shift turned on. Changes you make by hand last until Night Shift next turns on or off.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var presetItems: some View {
        if !store.presets.isEmpty {
            Divider()
            ForEach(store.presets) { preset in
                Text(preset.name).tag(preset.id.uuidString)
            }
        }
    }
}

/// The preset actions shared by the panel's preset buttons and the Settings list.
struct PresetMenuItems: View {
    let preset: LightPreset
    let index: Int
    let count: Int
    let apply: () -> Void
    let rename: () -> Void
    let delete: () -> Void
    var showsEditPresets = true
    let lights: [ElgatoDevice]
    @ObservedObject private var store = PresetStore.shared

    var body: some View {
        Button("Apply", action: apply)
        Button("Update with Current Lights") { store.update(preset, from: lights) }
        Divider()
        Button("Rename…", action: rename)
        Button("Duplicate") { store.duplicate(preset) }
        Button("Move Left") { store.move(preset, by: -1) }.disabled(index == 0)
        Button("Move Right") { store.move(preset, by: 1) }.disabled(index >= count - 1)
        if showsEditPresets {
            Divider()
            Button("Edit Presets…") { openSettingsWindow() }
        }
        Divider()
        Button("Delete…", role: .destructive, action: delete)
    }
}

/// One preset in the panel: click to apply, ⌘1–⌘9 for the first nine,
/// right-click for the other actions.
private struct PresetButton: View {
    let preset: LightPreset
    let index: Int
    let count: Int
    var hasShortcut = true
    var showsShortcut = false
    var isActive = false
    let lights: [ElgatoDevice]
    @ObservedObject var senders: LightSenders
    @ObservedObject private var store = PresetStore.shared
    @State private var isRenaming = false
    @State private var isConfirmingDelete = false
    @State private var name = ""

    var body: some View {
        let base = Button(action: apply) {
            HStack(spacing: 4) {
                Text(preset.name)
                    .lineLimit(1)
                if showsShortcut, index < 9 {
                    Text("⌘\(index + 1)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
        }
        let styled = Group {
            if isActive {
                base.buttonStyle(.borderedProminent)
            } else {
                base.buttonStyle(.bordered)
            }
        }
        let button = styled
            .controlSize(.small)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .overlay(alignment: .trailing) {
                if store.recentlyUpdated == preset.id {
                    Label("Updated", systemImage: "checkmark")
                        .labelStyle(.iconOnly)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.trailing, 6)
                        .transition(.opacity)
                        .accessibilityLabel("Updated")
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsShortcut)
            .animation(.easeOut(duration: 0.2), value: store.recentlyUpdated)
            .help(index < 9 ? "\(preset.name) (⌘\(index + 1))" : preset.name)
            .accessibilityLabel("Apply preset \(preset.name)")
            .accessibilityHint(index < 9 ? "Command \(index + 1)" : "")
            .contextMenu {
                PresetMenuItems(preset: preset, index: index, count: count, apply: apply,
                                rename: { name = preset.name; isRenaming = true },
                                delete: { isConfirmingDelete = true }, lights: lights)
            }
            .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Rename Preset").font(.headline)
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                        .onSubmit(commitRename)
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { isRenaming = false }
                            .keyboardShortcut(.cancelAction)
                        Button("Rename", action: commitRename)
                            .keyboardShortcut(.defaultAction)
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding()
            }
            .confirmationDialog("Delete “\(preset.name)”?", isPresented: $isConfirmingDelete) {
                Button("Delete", role: .destructive) { store.delete(preset) }
            }
        Group {
            if hasShortcut, index < 9 {
                button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            } else {
                button
            }
        }
    }

    private func commitRename() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        store.rename(preset, to: trimmed)
        isRenaming = false
    }

    private func apply() {
        for light in lights {
            guard let setting = preset.settings[light.macAddress] else { continue }
            light.isOn = setting.on
            light.brightness = setting.brightness
            light.temperature = setting.kelvin
            senders.send(to: light, on: setting.on, brightness: setting.brightness, kelvin: setting.kelvin)
        }
    }
}

enum SettingsTab: Hashable, CaseIterable {
    case lights, presets, automation, devices, shortcuts, general
}

/// Lets the menu bar panel open Settings on a given tab and ask for the
/// Save as Preset popover.
@MainActor
final class SettingsNavigator: ObservableObject {
    static let shared = SettingsNavigator()
    @Published var tab: SettingsTab = .lights
    @Published var saveRequested = false

    func openToSavePreset() {
        tab = .lights
        saveRequested = true
        openSettingsWindow()
    }
}
