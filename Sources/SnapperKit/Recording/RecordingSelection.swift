import AppKit
import SwiftUI

/// What the picker has been pointed at so far.
@MainActor
final class RecordingSelectionModel: ObservableObject {
    struct Window: Equatable {
        let id: CGWindowID
        /// Global AppKit coordinates.
        let frame: CGRect
        let app: String
    }

    enum Choice: Equatable {
        case area(CGRect, NSScreen)
        case screen(NSScreen)
        case window(Window)
    }

    @Published var choice: Choice?
    @Published var hovered: Window?

    /// Front to back, as of when the picker opened. Everything stands still underneath it.
    let windows: [Window]

    init(windows: [Window]? = nil) {
        self.windows = windows ?? Self.windowsOnScreen()
    }

    var frame: CGRect? {
        switch choice {
        case .area(let rect, _): rect
        case .screen(let screen): screen.frame
        case .window(let window): window.frame
        case nil: nil
        }
    }

    var target: RecordingTarget? {
        switch choice {
        case .area(let rect, let screen):
            DisplayLocator.displayID(for: screen).map { .area(displayID: $0, rect: rect) }
        case .screen(let screen):
            DisplayLocator.displayID(for: screen).map { .area(displayID: $0, rect: screen.frame) }
        case .window(let window): .window(id: window.id, frame: window.frame)
        case nil: nil
        }
    }

    func window(at point: CGPoint) -> Window? {
        windows.first { $0.frame.contains(point) }
    }

    /// Ordinary windows, without the Dock, menu bar and other furniture. Reading where windows are
    /// needs no permission.
    static func windowsOnScreen() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        // Core Graphics measures down from the top of the first display, AppKit up from its bottom.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowAlpha as String] as? Double ?? 1 > 0.05,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String],
                  let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary),
                  frame.width >= 60, frame.height >= 60 else { return nil }
            let place = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
            // Utilities lay invisible windows over the whole screen to draw on. They are in front of
            // everything, so without this they would be all that could ever be picked.
            if NSScreen.screens.contains(where: { place.contains($0.frame) }),
               let pid = info[kCGWindowOwnerPID as String] as? pid_t,
               NSRunningApplication(processIdentifier: pid)?.activationPolicy != .regular { return nil }
            return Window(id: id,
                          frame: place,
                          app: info[kCGWindowOwnerName as String] as? String ?? "")
        }
    }
}

/// Puts the picker on every display: drag an area, click a window, or take the whole screen, then
/// set the options and record.
@MainActor
final class RecordingSelectionController {
    private let settings: SettingsStore
    private let model = RecordingSelectionModel()
    private var overlays: [RecordingOverlayPanel] = []
    private var toolbar: RecordingOverlayPanel?
    private var keyMonitor: Any?
    private var screenObserver: NSObjectProtocol?

    var onRecord: ((RecordingTarget) -> Void)?
    var onCancel: (() -> Void)?

    /// Over the Dock and the menu bar, but under pop-up menus, which the toolbar has to open.
    static let overlayLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 2)
    static let controlsLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func show() {
        for screen in NSScreen.screens {
            let panel = RecordingOverlayPanel(frame: screen.frame, level: Self.overlayLevel)
            let view = RecordingSelectionView(model: model, screen: screen)
            view.onChange = { [weak self] in self?.selectionChanged() }
            view.onConfirm = { [weak self] in self?.record() }
            panel.contentView = view
            panel.orderFrontRegardless()
            overlays.append(panel)
        }

        let bar = RecordingToolbar(
            settings: settings, model: model,
            onWholeScreen: { [weak self] in
                guard let self, let screen = self.currentScreen else { return }
                self.model.choice = .screen(screen)
                self.selectionChanged()
            },
            onRecord: { [weak self] in self?.record() },
            onCancel: { [weak self] in self?.cancel() })
        let panel = RecordingOverlayPanel(hosting: NSHostingView(rootView: bar), level: Self.controlsLevel)
        panel.isMovableByWindowBackground = true
        toolbar = panel
        placeToolbar()
        panel.orderFrontRegardless()

        let pointerScreen = DisplayLocator.screenUnderPointer
        (overlays.first { $0.frame == pointerScreen?.frame } ?? overlays.first)?.makeKey()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: self.escape(); return nil
            case 36, 76: self.record(); return nil
            default: return event
            }
        }
        // A display coming or going leaves the overlays on the wrong places.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } }
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        (overlays + [toolbar].compactMap { $0 }).forEach { $0.orderOut(nil) }
        overlays = []
        toolbar = nil
    }

    private func cancel() {
        close()
        onCancel?()
    }

    /// Esc lets go of the selection first, and closes the picker second.
    private func escape() {
        guard model.choice != nil else { return cancel() }
        model.choice = nil
        selectionChanged()
    }

    private func record() {
        guard let target = model.target else {
            NSSound.beep()
            return
        }
        close()
        onRecord?(target)
    }

    private var currentScreen: NSScreen? {
        switch model.choice {
        case .area(_, let screen), .screen(let screen): screen
        case .window(let window):
            NSScreen.screens.max { area($0.frame.intersection(window.frame)) < area($1.frame.intersection(window.frame)) }
        case nil: DisplayLocator.screenUnderPointer ?? NSScreen.main
        }
    }

    private func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }

    private func selectionChanged() {
        overlays.forEach { $0.contentView?.needsDisplay = true }
        placeToolbar()
    }

    private func placeToolbar() {
        guard let toolbar, let screen = currentScreen else { return }
        let visible = screen.visibleFrame
        let size = toolbar.frame.size
        if let frame = model.frame {
            toolbar.setFrameOrigin(RecordingGeometry.controlsOrigin(size: size, target: frame, visible: visible))
        } else {
            toolbar.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 80))
        }
    }
}

/// A borderless panel that can take the keyboard without bringing Snapper forward, so the app being
/// recorded keeps looking like the one in use.
final class RecordingOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        allowsToolTipsWhenApplicationIsInactive = true
    }

    /// Sized to what it holds.
    convenience init(hosting view: NSView, level: NSWindow.Level) {
        view.layoutSubtreeIfNeeded()
        self.init(frame: CGRect(origin: .zero, size: view.fittingSize), level: level)
        contentView = view
    }

    // AppKit would push a full-screen panel down from under the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Dims one display and handles the mouse on it.
final class RecordingSelectionView: NSView {
    private enum Drag {
        case none
        /// The button is down, but has not moved far enough to be more than a click.
        case pressed(CGPoint)
        case drawing(CGPoint)
        case moving(CGPoint, CGRect)
        case resizing(dx: Int, dy: Int, CGRect)
    }

    private let model: RecordingSelectionModel
    private let screen: NSScreen
    private var drag = Drag.none

    var onChange: (() -> Void)?
    var onConfirm: (() -> Void)?

    init(model: RecordingSelectionModel, screen: NSScreen) {
        self.model = model
        self.screen = screen
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                                                              .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Choose what to record. Drag an area or click a window.")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func global(_ event: NSEvent) -> CGPoint {
        let point = event.locationInWindow
        return CGPoint(x: point.x + screen.frame.minX, y: point.y + screen.frame.minY)
    }

    private func local(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    }

    // MARK: - Mouse

    override func mouseMoved(with event: NSEvent) {
        let point = global(event)
        let hovered = model.choice == nil ? model.window(at: point) : nil
        if hovered != model.hovered {
            model.hovered = hovered
            onChange?()
        }
        updateCursor(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        guard model.hovered != nil else { return }
        model.hovered = nil
        onChange?()
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: global(event)) }

    private func updateCursor(at point: CGPoint) {
        guard case .area(let rect, _) = model.choice else { return NSCursor.crosshair.set() }
        if let (dx, dy) = handle(at: point, of: rect) {
            let position: NSCursor.FrameResizePosition = switch (dx, dy) {
            case (-1, 1): .topLeft
            case (0, 1): .top
            case (1, 1): .topRight
            case (-1, 0): .left
            case (1, 0): .right
            case (-1, -1): .bottomLeft
            case (0, -1): .bottom
            default: .bottomRight
            }
            NSCursor.frameResize(position: position, directions: .all).set()
        } else if rect.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = global(event)
        if case .area(let rect, let owner) = model.choice, owner == screen {
            if let (dx, dy) = handle(at: point, of: rect) {
                drag = .resizing(dx: dx, dy: dy, rect)
                return
            }
            if rect.contains(point) {
                if event.clickCount == 2 { onConfirm?(); return }
                drag = .moving(point, rect)
                return
            }
        }
        drag = .pressed(point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = global(event)
        switch drag {
        case .none: return
        case .pressed(let start):
            guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
            drag = .drawing(start)
            model.hovered = nil
            fallthrough
        case .drawing:
            guard case .drawing(let start) = drag else { return }
            model.choice = .area(RecordingGeometry.selection(from: start, to: point, in: screen.frame,
                                                             square: event.modifierFlags.contains(.shift)), screen)
        case .moving(let start, let rect):
            NSCursor.closedHand.set()
            let bounds = screen.frame
            let x = min(max(rect.minX + point.x - start.x, bounds.minX), bounds.maxX - rect.width)
            let y = min(max(rect.minY + point.y - start.y, bounds.minY), bounds.maxY - rect.height)
            model.choice = .area(CGRect(x: x.rounded(), y: y.rounded(), width: rect.width, height: rect.height), screen)
        case .resizing(let dx, let dy, let rect):
            let from = CGPoint(x: dx > 0 ? rect.minX : rect.maxX, y: dy > 0 ? rect.minY : rect.maxY)
            let to = CGPoint(x: dx == 0 ? rect.minX : point.x, y: dy == 0 ? rect.minY : point.y)
            model.choice = .area(RecordingGeometry.selection(from: from, to: to, in: screen.frame), screen)
        }
        onChange?()
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = .none }
        switch drag {
        case .pressed(let point):
            // A click: the window under it, or nothing at all.
            model.choice = model.window(at: point).map { .window($0) }
            model.hovered = nil
        case .drawing, .resizing:
            if case .area(let rect, _) = model.choice,
               min(rect.width, rect.height) < RecordingGeometry.minimumSide {
                model.choice = nil
            }
        case .moving, .none: break
        }
        onChange?()
        updateCursor(at: global(event))
    }

    /// Which edge or corner is under the pointer, as a direction out from the middle.
    private func handle(at point: CGPoint, of rect: CGRect) -> (Int, Int)? {
        let reach: CGFloat = 7
        guard rect.insetBy(dx: -reach, dy: -reach).contains(point) else { return nil }
        let dx = abs(point.x - rect.minX) <= reach ? -1 : abs(point.x - rect.maxX) <= reach ? 1 : 0
        let dy = abs(point.y - rect.minY) <= reach ? -1 : abs(point.y - rect.maxY) <= reach ? 1 : 0
        return dx == 0 && dy == 0 ? nil : (dx, dy)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(CGColor(gray: 0, alpha: model.choice == nil ? 0.25 : 0.45))
        context.fill(bounds)

        if let frame = model.frame {
            let hole = local(frame)
            context.clear(hole)
            // Not quite clear: the mouse goes straight through a window where nothing is drawn.
            context.setFillColor(CGColor(gray: 0, alpha: 0.01))
            context.fill(hole)
            context.setStrokeColor(.white)
            context.setLineWidth(1.5)
            context.stroke(hole.insetBy(dx: -0.75, dy: -0.75))
            if case .area(let rect, _) = model.choice { drawHandles(of: local(rect), in: context) }
        } else if let hovered = model.hovered {
            let rect = local(hovered.frame)
            context.clear(rect)
            context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor)
            context.fill(rect)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(3)
            context.stroke(rect.insetBy(dx: 1.5, dy: 1.5))
        }
    }

    private func drawHandles(of rect: CGRect, in context: CGContext) {
        context.setFillColor(.white)
        context.setShadow(offset: .zero, blur: 2, color: CGColor(gray: 0, alpha: 0.6))
        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] where !(x == rect.midX && y == rect.midY) {
                context.fillEllipse(in: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
            }
        }
        context.setShadow(offset: .zero, blur: 0, color: nil)
    }
}
