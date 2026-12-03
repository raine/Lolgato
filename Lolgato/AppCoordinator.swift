import Combine
import KeyboardShortcuts
import os
import SwiftUI

class AppState: ObservableObject {
    @AppStorage("lightsOnWithCamera") var lightsOnWithCamera: Bool = false
    @AppStorage("lightsOffOnSleep") var lightsOffOnSleep: Bool = false
    @AppStorage("syncWithNightShift") var syncWithNightShift: Bool = false
    @AppStorage("wakeOnCameraDetectionEnabled") var wakeOnCameraDetectionEnabled: Bool = false
    @AppStorage("automaticDeviceDiscoveryEnabled") var automaticDeviceDiscoveryEnabled: Bool = true
    @AppStorage("optionClickTogglesLights") var optionClickTogglesLights: Bool = true

    @AppStorage("wakeOnCameraInfoJSON") private var wakeOnCameraInfoJSON: String = ""

    @Published var selectedCamera: StoredCameraInfo? {
        didSet {
            if let newCamera = selectedCamera,
               let data = try? JSONEncoder().encode(newCamera),
               let jsonString = String(data: data, encoding: .utf8)
            {
                wakeOnCameraInfoJSON = jsonString
            } else {
                wakeOnCameraInfoJSON = ""
            }
        }
    }

    init() {
        if let data = wakeOnCameraInfoJSON.data(using: .utf8),
           let cameraInfo = try? JSONDecoder().decode(StoredCameraInfo.self, from: data)
        {
            self.selectedCamera = cameraInfo
        } else {
            self.selectedCamera = nil
        }
    }
}

class AppCoordinator: ObservableObject {
    @Published var appState: AppState
    @Published var deviceManager: ElgatoDeviceManager
    let cameraMonitor: CameraMonitor

    lazy var lightCameraController: LightCameraController = .init(
        deviceManager: deviceManager,
        appState: appState,
        cameraStatusPublisher: cameraDetector.cameraStatusPublisher,
    )

    lazy var lightSystemStateController: LightSystemStateController = .init(
        deviceManager: deviceManager,
        appState: appState,
    )

    lazy var nightShiftSyncController: NightShiftSyncController = .init(
        deviceManager: deviceManager,
        appState: appState,
    )

    private var cameraDetector: CameraUsageDetector
    private var cancellables = Set<AnyCancellable>()
    private var statusItemController: StatusItemController?
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: "AppCoordinator",
    )

    init() {
        let version = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        logger.info("Application started - Version: \(version)")
        let discovery = ElgatoDiscovery()
        deviceManager = ElgatoDeviceManager(discovery: discovery)
        appState = AppState()
        cameraDetector = CameraUsageDetector()
        cameraMonitor = CameraMonitor()

        setupControllers()
        setupBindings()
        setupShortcuts()
        setupOptionClick()

        Task { @MainActor in
            deviceManager.loadDevicesFromPersistentStorage()
            if appState.automaticDeviceDiscoveryEnabled {
                deviceManager.startDiscovery()
            }
        }
    }

    private func setupControllers() {
        _ = lightCameraController
        _ = lightSystemStateController
        _ = nightShiftSyncController
    }

    private func setupBindings() {
        cameraDetector.updateMonitoring(enabled: appState.lightsOnWithCamera)

        appState.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                self.cameraDetector.updateMonitoring(enabled: self.appState.lightsOnWithCamera)
            }
            .store(in: &cancellables)
    }

    /// The menu bar icon and its panel. The app owns the status item, rather
    /// than using SwiftUI's MenuBarExtra, so Option-click can switch the
    /// lights instead of opening the panel.
    private func setupOptionClick() {
        statusItemController = StatusItemController(coordinator: self)
    }

    private func setupShortcuts() {
        KeyboardShortcuts.onKeyUp(for: .toggleLights) { [weak self] in
            Task { @MainActor in
                await self?.deviceManager.toggleAllLights()
            }
        }

        KeyboardShortcuts.onKeyUp(for: .increaseBrightness) { [weak self] in
            Task { @MainActor in
                guard let deviceManager = self?.deviceManager else { return }
                let currentBrightness = deviceManager.devices
                    .filter(\.isOnline)
                    .map(\.brightness)
                    .max() ?? 0
                let newBrightness = min(currentBrightness + 10, 100)
                await deviceManager.setAllLightsBrightness(newBrightness)
            }
        }

        KeyboardShortcuts.onKeyUp(for: .decreaseBrightness) { [weak self] in
            Task { @MainActor in
                guard let deviceManager = self?.deviceManager else { return }
                let currentBrightness = deviceManager.devices
                    .filter(\.isOnline)
                    .map(\.brightness)
                    .max() ?? 0
                let newBrightness = max(currentBrightness - 10, 0)
                await deviceManager.setAllLightsBrightness(newBrightness)
            }
        }

        KeyboardShortcuts.onKeyUp(for: .increaseTemperature) { [weak self] in
            Task { @MainActor in
                guard let deviceManager = self?.deviceManager else { return }

                // Disable night shift sync when manually adjusting temperature
                if let self, self.appState.syncWithNightShift {
                    self.appState.syncWithNightShift = false
                }

                let currentTemp = deviceManager.devices
                    .filter(\.isOnline)
                    .map(\.temperature)
                    .max() ?? 4000
                let newTemp = min(currentTemp + 500, 7000)
                await deviceManager.setAllLightsTemperature(newTemp)
            }
        }

        KeyboardShortcuts.onKeyUp(for: .decreaseTemperature) { [weak self] in
            Task { @MainActor in
                guard let deviceManager = self?.deviceManager else { return }

                // Disable night shift sync when manually adjusting temperature
                if let self, self.appState.syncWithNightShift {
                    self.appState.syncWithNightShift = false
                }

                let currentTemp = deviceManager.devices
                    .filter(\.isOnline)
                    .map(\.temperature)
                    .max() ?? 4000
                let newTemp = max(currentTemp - 500, 2900)
                await deviceManager.setAllLightsTemperature(newTemp)
            }
        }

        KeyboardShortcuts.onKeyUp(for: .toggleNightShiftSync) { [weak self] in
            Task { @MainActor in
                guard let self else { return }

                // Toggle the Night Shift sync state
                self.appState.syncWithNightShift.toggle()

                // Log the change
                let newState = self.appState.syncWithNightShift ? "enabled" : "disabled"
                self.logger.info("Night Shift sync \(newState) via keyboard shortcut")
            }
        }
    }
}

/// Owns the menu bar icon. A click opens the light panel in a popover;
/// Option-click (when enabled in Settings) switches every light on or off.
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private weak var coordinator: AppCoordinator?
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: "StatusItem",
    )
    private var dismissMonitors: [Any] = []
    private var iconUpdates: AnyCancellable?
    private let hoverLabel = HoverLabel()
    private var hoverDelay: Timer?
    private var hoverWatch: Timer?
    /// Seconds the pointer rests on the icon before the label shows.
    private static let hoverDelaySeconds: TimeInterval = 1
    private var stateRefresh: Timer?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()
        if let button = statusItem.button {
            button.setAccessibilityLabel("Lolgato")
            button.setAccessibilityHelp("Click to show light controls. Option-click to turn all lights on or off.")
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        if let button = statusItem.button {
            let tracker = HoverTrackingView(frame: button.bounds)
            tracker.autoresizingMask = [.width, .height]
            tracker.onEnter = { [weak self] in self?.pointerEnteredIcon() }
            tracker.onExit = { [weak self] in self?.hideHoverLabel() }
            button.addSubview(tracker)
        }
        updateIcon()
        // objectWillChange fires before the new values are stored, so read
        // them on the next pass of the main queue.
        iconUpdates = coordinator.deviceManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIcon() }
        // Lights can also change from their own buttons or another computer.
        stateRefresh = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak coordinator] _ in
            guard let coordinator else { return }
            Task { @MainActor in await coordinator.deviceManager.refreshAllLights() }
        }
        // The app closes the panel itself (see `watchForDismissal`). With
        // `.transient`, a press on the icon closed the panel and could also
        // reach `clicked(_:)`, which opened it again.
        popover.behavior = .applicationDefined
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(popoverDidClose(_:)),
            name: NSPopover.didCloseNotification,
            object: popover,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil,
        )
        let menu = LolgatoMenu(
            appState: coordinator.appState,
            deviceManager: coordinator.deviceManager,
            closePanel: { [weak self] in self?.popover.performClose(nil) },
        )
        let host = NSHostingController(rootView: menu)
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
    }

    /// The icon's screen fills from the left in proportion to the share of
    /// lights that are on: an outline when all are off, full when all are on.
    private func updateIcon() {
        guard let button = statusItem.button, let coordinator else { return }
        let lights = coordinator.deviceManager.devices.filter { $0.isManaged && $0.isOnline && !$0.macAddress.isEmpty }
        let onCount = lights.filter(\.isOn).count
        let fraction = lights.isEmpty ? 0 : Double(onCount) / Double(lights.count)
        let state = switch onCount {
        case 0: "all lights off"
        case lights.count: "all lights on"
        default: "\(onCount) of \(lights.count) lights on"
        }
        if fraction != shownFraction || button.image == nil {
            button.image = Self.icon(filled: fraction)
            shownFraction = fraction
        }
        button.setAccessibilityValue(state)
        hoverText = Self.summary(of: lights, state: state)
        if hoverLabel.isVisible {
            hoverLabel.update(text: hoverText)
        }
    }

    private var hoverText = ""

    // MARK: Hover label

    // macOS 27 never shows `button.toolTip` for a menu bar icon (a bare
    // status item with only a tooltip shows none either), so the app draws
    // its own label under the icon.

    private var isPointerOnIcon: Bool {
        let iconFrame = statusItem.button?.window?.frame ?? .zero
        return iconFrame.contains(NSEvent.mouseLocation)
    }

    private func pointerEnteredIcon() {
        hoverDelay?.invalidate()
        hoverDelay = Timer.scheduledTimer(withTimeInterval: Self.hoverDelaySeconds, repeats: false) { [weak self] _ in
            self?.showHoverLabel()
        }
    }

    private func showHoverLabel() {
        let isMouseButtonDown = NSEvent.pressedMouseButtons != 0
        guard isPointerOnIcon, !popover.isShown, !isMouseButtonDown,
              let iconFrame = statusItem.button?.window?.frame
        else { return }
        hoverLabel.show(text: hoverText, below: iconFrame)
        // A missed exit event would leave the label on screen, so also watch
        // the pointer while the label is up.
        hoverWatch?.invalidate()
        hoverWatch = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.isPointerOnIcon {
                self.hideHoverLabel()
            }
        }
    }

    private func hideHoverLabel() {
        hoverDelay?.invalidate()
        hoverDelay = nil
        hoverWatch?.invalidate()
        hoverWatch = nil
        hoverLabel.hide()
    }

    private var shownFraction: Double = -1

    /// One line per light for the icon's tooltip, e.g. "Zack's Left: 46%, 3800K".
    static func summary(of lights: [ElgatoDevice], state: String) -> String {
        guard !lights.isEmpty else { return "Lolgato: no lights found" }
        let lines = lights.sorted { $0.order < $1.order }.map { light in
            light.isOn ? "\(light.name): \(light.brightness)%, \((light.temperature + 50) / 100 * 100)K" : "\(light.name): off"
        }
        return (["Lolgato: \(state)"] + lines).joined(separator: "\n")
    }

    /// Draws the light-panel glyph 16 points tall, close to other menu bar
    /// icons: a rounded outline on a stand, with an inner fill `fraction`
    /// wide. Coordinates are in the original SVG's 24-point grid, where the
    /// glyph spans x 4–20 and y 5–20. The fill width snaps to a pixel so each
    /// extra light that turns on shows, up to about 20 lights.
    static func icon(filled fraction: Double) -> NSImage {
        let glyph = NSRect(x: 4, y: 5, width: 16, height: 15)
        let scale = 16 / glyph.height
        let size = NSSize(width: glyph.width * scale, height: 16)
        let image = NSImage(size: size, flipped: true) { _ in
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            transform.translateX(by: -glyph.minX, yBy: -glyph.minY)
            transform.concat()
            NSColor.black.set()
            let outline = NSBezierPath(roundedRect: NSRect(x: 5, y: 6, width: 14, height: 8.948), xRadius: 2, yRadius: 2)
            outline.lineWidth = 2
            outline.stroke()
            NSBezierPath(rect: NSRect(x: 11, y: 14, width: 2, height: 6)).fill()
            if fraction > 0 {
                let fullWidth = 10.0
                let pixel = 1 / (scale * 2)
                let width = max((fullWidth * fraction / pixel).rounded() * pixel, pixel)
                let fill = NSRect(x: 7, y: 8.2, width: width, height: 4.55)
                NSBezierPath(roundedRect: fill, xRadius: 0.7, yRadius: 0.7).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let coordinator else { return }
        hideHoverLabel()
        // The click event macOS hands a status item carries no modifier keys
        // (modifierFlags is 0 even with Option held, seen on macOS 27), so
        // also read the keyboard's current state.
        let event = NSApp.currentEvent
        let eventModifiers = event?.modifierFlags ?? []
        let heldModifiers = eventModifiers.union(NSEvent.modifierFlags)
        let isRightClick = event?.type == .rightMouseUp
        let isOptionClick = !isRightClick && heldModifiers.contains(.option)
        logger.debug("Menu bar icon clicked: option=\(isOptionClick, privacy: .public) rightClick=\(isRightClick, privacy: .public) panelOpen=\(self.popover.isShown, privacy: .public)")
        if isOptionClick, coordinator.appState.optionClickTogglesLights {
            popover.performClose(nil)
            Task { @MainActor in await coordinator.deviceManager.flipAllLights() }
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // macOS may not bring this app forward on request, so an open
            // Settings window would stay buried under the app in front.
            // Raise it with the panel.
            let openWindows = NSApp.windows.filter { $0.styleMask.contains(.titled) && $0.isVisible }
            openWindows.forEach { $0.orderFrontRegardless() }
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
            watchForDismissal()
        }
    }

    // MARK: Closing the panel

    /// Closes the panel on a click anywhere else, on Escape, and when another
    /// app comes forward. A press on the menu bar icon is left to
    /// `clicked(_:)`, so one press closes the panel exactly once.
    private func watchForDismissal() {
        stopWatchingForDismissal()
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Presses in other apps, on the desktop, and on the rest of the menu bar.
        let outside = NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] _ in
            guard let self, !self.isPointerOnIcon else { return }
            self.popover.performClose(nil)
        }
        // Presses in this app's ordinary windows, such as Settings. The
        // panel's own window and the menus it opens have no title bar.
        let inside = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
            let isOrdinaryWindow = event.window?.styleMask.contains(.titled) == true
            if isOrdinaryWindow {
                self?.popover.performClose(nil)
            }
            return event
        }
        let escapeKeyCode: UInt16 = 53
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == escapeKeyCode else { return event }
            let isPanelKey = event.window != nil && event.window == self.popover.contentViewController?.view.window
            guard isPanelKey else { return event }
            self.popover.performClose(nil)
            return nil
        }
        dismissMonitors = [outside, inside, escape].compactMap(\.self)
    }

    private func stopWatchingForDismissal() {
        dismissMonitors.forEach(NSEvent.removeMonitor)
        dismissMonitors = []
    }

    @objc private func popoverDidClose(_: Notification) {
        stopWatchingForDismissal()
    }

    /// Another app came forward, for example by Command-Tab. Pressing the
    /// menu bar icon can also take focus from the app; `clicked(_:)` handles
    /// that press.
    @objc private func appDidResignActive(_: Notification) {
        guard popover.isShown, !isPointerOnIcon else { return }
        popover.performClose(nil)
    }
}

/// Reports the pointer entering and leaving the menu bar icon. It sits on top
/// of the button but passes every click through to it.
private final class HoverTrackingView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil,
        ))
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func mouseEntered(with _: NSEvent) {
        onEnter?()
    }

    override func mouseExited(with _: NSEvent) {
        onExit?()
    }
}

/// A small label shown under the menu bar icon, styled like a system tooltip.
private final class HoverLabel {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var iconFrame = NSRect.zero
    private static let padding = NSSize(width: 8, height: 5)
    private static let gapBelowIcon: CGFloat = 4

    var isVisible: Bool {
        panel.isVisible
    }

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.setAccessibilityElement(false)

        let background = NSVisualEffectView()
        background.material = .toolTip
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 5
        background.layer?.masksToBounds = true
        panel.contentView = background

        label.font = NSFont.toolTipsFont(ofSize: 0)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 0
        background.addSubview(label)
    }

    func show(text: String, below iconFrame: NSRect) {
        self.iconFrame = iconFrame
        update(text: text)
        panel.orderFrontRegardless()
    }

    /// Sets the text and re-centers the label under the icon, kept on screen.
    func update(text: String) {
        label.stringValue = text
        label.sizeToFit()
        let size = NSSize(
            width: ceil(label.frame.width) + Self.padding.width * 2,
            height: ceil(label.frame.height) + Self.padding.height * 2,
        )
        label.setFrameOrigin(NSPoint(x: Self.padding.width, y: Self.padding.height))
        var origin = NSPoint(x: iconFrame.midX - size.width / 2, y: iconFrame.minY - Self.gapBelowIcon - size.height)
        let screen = NSScreen.screens.first { $0.frame.intersects(iconFrame) } ?? NSScreen.main
        if let bounds = screen?.frame {
            origin.x = min(max(origin.x, bounds.minX + 4), bounds.maxX - size.width - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func hide() {
        panel.orderOut(nil)
    }
}

/// Opens the Settings window from outside a SwiftUI scene by choosing the
/// app menu's Settings item, which SwiftUI creates for the Settings scene.
@MainActor
func openSettingsWindow() {
    NSApp.activate(ignoringOtherApps: true)
    guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
          let index = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," })
    else { return }
    appMenu.performActionForItem(at: index)
}
