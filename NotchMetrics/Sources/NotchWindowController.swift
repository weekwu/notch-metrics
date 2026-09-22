import AppKit
import SwiftUI

@MainActor
final class NotchWindowController: NSObject {
    private let trigger: NSPanel
    private let card: NSPanel
    private var hideGeneration = 0
    private let presentation: NotchPresentation
    private let monitor: NotchMonitor
    private let cardWidth: CGFloat = 380

    init(monitor: NotchMonitor, presentation: NotchPresentation) {
        self.monitor = monitor
        self.presentation = presentation
        trigger = Self.makePanel(level: .statusBar)
        card = Self.makePanel(level: .statusBar)
        super.init()
        trigger.contentView = HoverTriggerView(presentation: presentation)
        trigger.acceptsMouseMovedEvents = true
        card.contentView = NSHostingView(rootView: NotchRootView(monitor: monitor, presentation: presentation))
        presentation.attach(self)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private static func makePanel(level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = false
        return panel
    }

    func show() {
        reposition()
        trigger.orderFrontRegardless()
        monitor.start()
    }

    func setExpanded(_ expanded: Bool) {
        hideGeneration += 1
        let generation = hideGeneration
        if expanded {
            reposition()
            card.orderFrontRegardless()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.hideGeneration == generation else { return }
                self.card.orderOut(nil)
            }
        }
    }

    func pointerWithinHoverRegion() -> Bool {
        let location = NSEvent.mouseLocation
        return trigger.frame.contains(location) || (card.isVisible && card.frame.contains(location))
    }

    @objc private func screenChanged() { reposition() }

    private func reposition() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let top = screen.frame.maxY
        let leftEdge = screen.auxiliaryTopLeftArea?.maxX
        let rightEdge = screen.auxiliaryTopRightArea?.minX
        let hasNotch = screen.safeAreaInsets.top > 0 && leftEdge != nil && rightEdge != nil
        let notchDepth = max(34, screen.safeAreaInsets.top)
        let notchWidth = hasNotch
            ? min(250, max(170, (rightEdge ?? 0) - (leftEdge ?? 0)))
            : 0
        let notchCenter = leftEdge.flatMap { left in rightEdge.map { (left + $0) / 2 } }
            ?? screen.frame.midX
        let cardHeight = notchDepth + 180
        let triggerHeight = notchDepth + 8
        let triggerWidth = hasNotch ? notchWidth + 16 : 210
        presentation.updateNotch(depth: notchDepth, width: notchWidth)
        trigger.setFrame(NSRect(x: notchCenter - triggerWidth / 2, y: top - triggerHeight,
                                width: triggerWidth, height: triggerHeight), display: true)
        card.setFrame(NSRect(x: notchCenter - cardWidth / 2, y: top - cardHeight,
                             width: cardWidth, height: cardHeight), display: true)
    }
}

@MainActor
private final class HoverTriggerView: NSView {
    private let presentation: NotchPresentation
    private var tracking: NSTrackingArea?

    init(presentation: NotchPresentation) {
        self.presentation = presentation
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { presentation.triggerHoverChanged(true) }
    override func mouseMoved(with event: NSEvent) { presentation.triggerHoverChanged(true) }
    override func mouseExited(with event: NSEvent) { presentation.triggerHoverChanged(false) }
    override func mouseDown(with event: NSEvent) { presentation.togglePinned() }
}

@MainActor final class NotchAppDelegate: NSObject, NSApplicationDelegate {
    let monitor = NotchMonitor()
    let presentation = NotchPresentation()
    private var controller: NotchWindowController?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = NotchWindowController(monitor: monitor, presentation: presentation)
        presentation.onOpenSettings = { [weak self] in self?.showSettings() }
        controller?.show()
    }

    private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 350), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Notch Metrics 设置"
            window.contentView = NSHostingView(rootView: NotchSettings(monitor: monitor, presentation: presentation))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) { monitor.stop() }
}
