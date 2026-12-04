import AppKit
import Carbon.HIToolbox
import Combine

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let settings = SettingsStore.shared
    private let bindings = HotkeyBindings.shared

    private lazy var coordinator = CaptureCoordinator(settings: settings)
    private lazy var recording = RecordingCoordinator(settings: settings)
    private lazy var editor = RecordingEditorController(settings: settings)
    private lazy var preview = PreviewController(settings: settings, bindings: bindings)
    private lazy var runner = QuickActionRunner(settings: settings)
    private lazy var ocr = OCRService(settings: settings)
    private lazy var settingsWindow = SettingsWindowController(
        settings: settings,
        bindings: bindings,
        onHotkeysChanged: { [weak self] in
            self?.registerGlobalHotkeys()
            // The menu's badges name the shortcuts, so they have to follow a change too.
            self?.rebuildStatusMenu()
        },
        onRunSetup: { [weak self] in self?.setup.show() }
    )
    private let reviewPanel = OCRReviewPanel()
    private lazy var setup = SetupWindowController(settings: settings, bindings: bindings)
    /// Lazy so the command-line modes, which never touch history, do not create the support folder
    /// or rewrite the index just by starting up — `--uninstall-plan` always reported that folder as
    /// present for that reason.
    private lazy var history = CaptureStore.shared
    private lazy var markup = MarkupWindowController(settings: settings)
    private lazy var updates = AppUpdater.shared

    private var cancellables = Set<AnyCancellable>()
    private var globalTokens: [HotkeyToken] = []
    /// The most recent capture, so "copy text from last capture" has something to work on.
    private var lastCapture: CaptureResult?
    private var recentMenuItem: NSMenuItem?
    /// Prunes scratch while the app runs. Launch alone was not enough for an app that starts at
    /// login and then stays up for weeks.
    private var scratchTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var uninstallObserver: NSObjectProtocol?
    private var inputSourceObserver: NSObjectProtocol?
    /// Set once the uninstaller has run, after which nothing may be written back.
    private var hasBeenUninstalled = false

    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--ocr-test") {
            runDiagnostic { await OCRSelfTest.run() }
            return
        }
        if CommandLine.arguments.contains("--menu-bar-status") {
            print(MenuBarStatus.report(settings: settings))
            exit(0)
        }
        if CommandLine.arguments.contains("--uninstall-plan") {
            Uninstaller.printPlan()
            exit(0)
        }
        if CommandLine.arguments.contains("--login-item-status") {
            print(LoginItem.diagnosticReport)
            exit(0)
        }
        if CommandLine.arguments.contains("--dump-shortcuts") {
            exit(ShortcutDump.run(bindings: bindings))
        }
        if let i = CommandLine.arguments.firstIndex(of: "--setup-demo") {
            let seconds = CommandLine.arguments.count > i + 1 ? Double(CommandLine.arguments[i + 1]) ?? 6 : 6
            let blocked = CommandLine.arguments.contains("--blocked")
            let guide = CommandLine.arguments.contains("--guide")
            runDiagnostic { [settings, bindings] in
                await SetupDemo.run(settings: settings, bindings: bindings, seconds: seconds,
                                    forceBlocked: blocked, openGuide: guide)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--settings-demo") {
            let name = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "general"
            let seconds = CommandLine.arguments.count > i + 2 ? Double(CommandLine.arguments[i + 2]) ?? 6 : 6
            let tab = SettingsTab(rawValue: name) ?? .general
            runDiagnostic { [settings, bindings] in
                await SettingsDemo.run(settings: settings, bindings: bindings, tab: tab, seconds: seconds)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--markup-demo") {
            let seconds = CommandLine.arguments.count > i + 1
                ? Double(CommandLine.arguments[i + 1]) ?? 8 : 8
            let tool = CommandLine.arguments.firstIndex(of: "--tool")
                .flatMap { CommandLine.arguments.count > $0 + 1 ? CommandLine.arguments[$0 + 1] : nil }
                .flatMap { MarkupTool(rawValue: $0) } ?? .arrow
            runDiagnostic { await MarkupDemo.run(seconds: seconds, tool: tool) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--preview-demo") {
            let seconds = CommandLine.arguments.count > i + 1
                ? Double(CommandLine.arguments[i + 1]) ?? 6 : 6
            let portrait = CommandLine.arguments.contains("--portrait")
            runDiagnostic { [settings] in
                await PreviewDemo.run(settings: settings, seconds: seconds, portrait: portrait)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--recording-demo") {
            let seconds = CommandLine.arguments.count > i + 1 ? Double(CommandLine.arguments[i + 1]) ?? 60 : 60
            runDiagnostic { await RecordingSelfTest.demo(seconds: seconds) }
            return
        }
        if CommandLine.arguments.contains("--recording-test") {
            runDiagnostic { await RecordingSelfTest.run() }
            return
        }
        if CommandLine.arguments.contains("--settings-test") {
            runDiagnostic { [settings, bindings] in
                await SettingsSelfTest.run(settings: settings, bindings: bindings)
            }
            return
        }
        if CommandLine.arguments.contains("--preview-test") {
            runDiagnostic { [settings] in await PreviewSelfTest.run(settings: settings) }
            return
        }
        if CommandLine.arguments.contains("--self-test") {
            runDiagnostic { [settings] in await SelfTest.run(settings: settings) }
            return
        }
        if CommandLine.arguments.contains("--update-check") {
            runDiagnostic { await UpdateSelfTest.run() }
            return
        }

        setStatusItem(visible: settings.showMenuBarIcon)
        wire()
        registerGlobalHotkeys()

        // Unsaved captures live in scratch indefinitely otherwise, and with automatic saving off
        // by default that is now the ordinary path rather than a corner case.
        scheduleScratchCleaning()
        observeUninstall()
        observeKeyboardLayout()

        // Re-register once setup closes: the user may have freed up a system shortcut, or taken
        // the offer to move Snapper onto ⌥⌘ combinations instead.
        setup.onFinish = { [weak self] in
            self?.registerGlobalHotkeys()
            self?.rebuildStatusMenu()
        }
        setup.showIfNeeded()

        if !PermissionsChecker.hasScreenRecordingAccess {
            PermissionsChecker.requestScreenRecordingAccess()
        }

        updates.start()
    }

    /// Quitting mid-recording finishes it first. The file is unreadable until it has been closed.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recording.isBusy else { return .terminateNow }
        Task { @MainActor in
            await recording.stopAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        scratchTimer?.invalidate()
        // Quitting with the editor open — from the menu, or a relaunch after setup or an update —
        // must keep what was drawn, as closing the window would. Terminating closes no windows.
        if !hasBeenUninstalled {
            markup.finishForTermination()
        }
    }

    /// The menu item. Unlike the automatic check this always reports back, including failures —
    /// someone who asked is waiting for an answer.
    @objc private func checkForUpdates() {
        updates.checkForUpdates()
    }

    // MARK: - Diagnostics

    /// Runs a command-line mode that drives the real settings, then puts back everything it
    /// touched — the stored preferences, shortcuts included, and the clipboard — before exiting.
    ///
    /// Without this, `--preview-test` left previews set to stay until dismissed with every quick
    /// action grabbed globally, and `--settings-test` reset a shortcut the user had chosen.
    private func runDiagnostic(_ body: @escaping @MainActor () async -> Int32) {
        let snapshot = DiagnosticSnapshot.take()
        Task { @MainActor in
            let status = await body()
            snapshot.restore()
            exit(status)
        }
    }

    // MARK: - Scratch

    private func scheduleScratchCleaning() {
        cleanScratch()
        let timer = Timer(timeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanScratch() }
        }
        timer.tolerance = 15 * 60
        RunLoop.main.add(timer, forMode: .common)
        scratchTimer = timer

        // A laptop that sleeps through the timer catches up on waking.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanScratch() }
        }
    }

    private func cleanScratch() {
        guard !hasBeenUninstalled else { return }
        ScratchCleaner.prune()
        // History was loaded before this ran, so entries for what was just pruned are dropped
        // here rather than lingering as dead menu items for the rest of the session.
        history.dropMissing()
    }

    /// Default shortcuts are letters, resolved through the keyboard layout. Switching layout moves
    /// them to other keys, so the global registrations — and the menu's badges — follow.
    private func observeKeyboardLayout() {
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.hasBeenUninstalled else { return }
                self.registerGlobalHotkeys()
                self.rebuildStatusMenu()
            }
        }
    }

    private func observeUninstall() {
        uninstallObserver = NotificationCenter.default.addObserver(
            forName: Uninstaller.didRemoveEverything, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Between Remove Everything and Quit, nothing may recreate what was just removed.
                self.hasBeenUninstalled = true
                self.updates.stop()
                self.scratchTimer?.invalidate()
                self.preview.dismiss(animated: false)
            }
        }
    }

    // MARK: - Wiring

    private func wire() {
        // dropFirst because subscribing to a @Published delivers the current value straight away,
        // and the launch path has already dealt with that — without it, starting up with the icon
        // hidden would announce it as though the user had just switched it off.
        settings.$showMenuBarIcon
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                self.setStatusItem(visible: visible)
                if !visible {
                    // The only way back to Settings, so it is worth saying out loud rather than
                    // leaving someone to discover that the app has apparently vanished.
                    HUD.shared.show("Menu bar icon hidden — open \(AppInfo.name) again for Settings",
                                    style: .info, duration: 4)
                }
            }
            .store(in: &cancellables)

        coordinator.onCaptured = { [weak self] result in
            guard let self else { return }
            self.lastCapture = result
            self.recordInHistory(result)
            self.preview.show(result)
        }

        coordinator.onTextCapture = { [weak self] result in
            guard let self else { return }
            self.lastCapture = result
            self.ocr.recognize(result, keepImage: true)

            // A text grab captures pixels only so they can be read, and reading works from the
            // image already in memory rather than from the file. With no preview offered there is
            // nothing left that could use it, so it goes now instead of sitting in scratch for a
            // week — asking for text should not quietly produce a screenshot.
            //
            // Only ever the scratch file from this grab: the quick action that reads text from a
            // capture the user *did* take goes through a different path, and deleting that one
            // would destroy their screenshot.
            if !self.settings.keepOCRImage, result.isTemporary {
                try? FileManager.default.removeItem(at: result.fileURL)
            }
        }

        coordinator.onError = { message in
            HUD.shared.show(message, style: .failure, duration: 3)
        }

        coordinator.onPermissionNeeded = {
            HUD.shared.show("Screen Recording permission is required", style: .failure, duration: 3)
            PermissionsChecker.openScreenRecordingSettings()
        }

        recording.onRecorded = { [weak self] result in
            guard let self else { return }
            // Not `lastCapture`: that is for reading text from, and a video has none.
            self.recordInHistory(result)
            self.preview.show(result)
        }
        recording.onError = coordinator.onError
        recording.onPermissionNeeded = coordinator.onPermissionNeeded
        recording.onWillRecord = { [weak self] in self?.preview.dismiss(animated: false) }
        recording.onStateChange = { [weak self] in self?.updateStatusItem() }

        // A trimmed recording, or a GIF made from one, carries on like any other capture.
        editor.onEdited = { [weak self] edited, previous in
            guard let self else { return }
            self.recordInHistory(edited, replacing: previous)
            self.preview.show(edited)
        }

        // A quick action fired while the preview is up.
        preview.onAction = { [weak self] action, result in
            self?.runner.run(action, on: result)
        }
        // Clicking the thumbnail goes to Snapper's own editor, as clicking the system's thumbnail goes
        // to its Markup. Handing the file to the default app instead landed people in Preview and its
        // markup, which is the one thing this app exists to replace. Open in Preview (⌘↩) is still in
        // the right-click menu for anyone who wants it.
        preview.onOpen = { [weak self] result in
            guard let self else { return }
            switch self.settings.previewClickAction {
            case .markup where !QuickAction.markup.isAvailable(for: result):
                self.runner.run(.openInPreview, on: result)
            case .markup: self.runner.run(.markup, on: result)
            case .openInPreview: self.runner.run(.openInPreview, on: result)
            }
        }

        runner.onRequestDismiss = { [weak self] result in
            self?.preview.dismiss(ifShowing: result.fileURL)
        }
        runner.onResultUpdated = { [weak self] result, previous in
            guard let self else { return }
            if !result.isRecording { self.lastCapture = result }
            self.preview.update(with: result, replacing: previous.fileURL)
            // Replacing the entry the capture had before it moved, rather than adding a second one
            // that points at a scratch file which no longer exists.
            self.recordInHistory(result, replacing: previous.fileURL)
        }
        runner.onDiscarded = { [weak self] result in
            guard let self else { return }
            // A discarded capture must stop being offered: not in Recent Captures, with a
            // thumbnail of what the user just threw away, and not to "Copy Text from Last Capture".
            self.history.remove(fileURL: result.fileURL)
            if self.lastCapture?.fileURL == result.fileURL {
                self.lastCapture = nil
            }
        }
        runner.onRequestOCR = { [weak self] result in
            self?.preview.dismiss(ifShowing: result.fileURL)
            self?.ocr.recognize(result, keepImage: false)
        }
        runner.onRequestMarkup = { [weak self] result in
            guard let self else { return }
            // The editor takes focus, so the preview's key grab has to end first.
            self.preview.dismiss()
            if result.isRecording {
                self.editor.open(result)
            } else {
                self.markup.open(result)
            }
        }

        // Closing the editor hands the marked-up capture back, so everything downstream — the
        // preview's quick actions, "copy text from last capture", the history entry — works on what
        // the user just drew rather than on the original.
        markup.onEdited = { [weak self] edited in
            guard let self else { return }
            self.lastCapture = edited
            self.recordInHistory(edited)
            // Back to where they were before markup was invoked, with the edits in place.
            self.preview.show(edited)
        }

        // A session closed because another capture was opened in the editor. Its edits are kept
        // and recorded, but its preview is not brought back: it would grab ⌘C and ⌘⌫ underneath
        // the editor that now has focus, so ⌘C copied the wrong image and ⌘⌫ deleted it.
        markup.onSuperseded = { [weak self] edited in
            self?.recordInHistory(edited)
        }

        markup.onSaved = { [weak self] url in
            guard let self,
                  let (image, scale) = try? ScreencaptureCLIEngine.loadImage(at: url) else { return }
            let saved = CaptureResult(fileURL: url, image: image, scale: scale, mode: .region, isTemporary: false)
            self.recordInHistory(saved)
        }

        // An OCR grab still shows a preview, so its quick actions work on the image too — except
        // under the text review panel, which has the keyboard: there a grabbed ⌘C copied the
        // image instead of the selected text, and ⌘⌫ discarded the capture.
        ocr.onKeepImage = { [weak self] result in
            guard let self else { return }
            self.preview.show(result, grabsKeys: !self.settings.showOCRReview)
        }

        ocr.onReview = { [weak self] outcome, _ in
            guard let self else { return }
            // The review window takes focus, which would otherwise strand a live key grab.
            self.preview.dismiss()
            self.reviewPanel.show(outcome) { edited in
                ClipboardWriter.write(text: edited)
                HUD.shared.show("Copied \(edited.count) characters")
            }
        }
    }

    private func recordInHistory(_ result: CaptureResult, replacing previous: URL? = nil) {
        guard settings.historyEnabled, !hasBeenUninstalled else { return }
        history.record(result, limit: settings.historyLimit, replacing: previous)
    }

    // MARK: - Hotkeys

    private func registerGlobalHotkeys() {
        HotkeyManager.shared.unregister(globalTokens)
        globalTokens = []

        var unavailable: Set<GlobalAction> = []
        for action in GlobalAction.allCases {
            let hotkey = bindings.hotkey(for: action)
            guard let token = HotkeyManager.shared.register(hotkey, handler: { [weak self] in
                self?.perform(action)
            }) else {
                // Owned by another app. Recorded so the Shortcuts tab can say so, instead of the
                // shortcut just quietly never working.
                NSLog("[Snapper] could not register \(action.title) (\(hotkey.displayString)) — another app owns it")
                unavailable.insert(action)
                continue
            }
            globalTokens.append(token)
        }
        HotkeyRegistry.shared.record(unavailable: unavailable)
    }

    private func perform(_ action: GlobalAction) {
        // The menu's capture items still work after the uninstaller has run, and a capture would
        // re-create the support and scratch folders it has just removed.
        guard !hasBeenUninstalled else { return }
        switch action {
        case .captureRegion:
            coordinator.capture(mode: .region)
        case .captureWindow:
            coordinator.capture(mode: .window)
        case .captureFullScreen:
            coordinator.capture(mode: .fullScreen(displayIndex: 1))
        case .recordScreen:
            recording.toggle()
        case .ocrRegion:
            coordinator.capture(mode: .regionForOCR)
        case .ocrLastCapture:
            guard let lastCapture else {
                HUD.shared.show("Nothing captured yet", style: .info)
                return
            }
            ocr.recognize(lastCapture, keepImage: false)
        }
    }

    // MARK: - Menu bar

    /// Adds or removes the menu bar icon. Removing it rather than leaving an invisible item behind
    /// keeps the menu bar's spacing honest for everything else sitting in it.
    private func setStatusItem(visible: Bool) {
        guard visible else {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
            return
        }
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "camera.viewfinder",
            accessibilityDescription: AppInfo.name
        )
        item.button?.image?.isTemplate = true
        let menu = buildMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusItem()
    }

    /// While recording, the icon becomes a running clock that stops the recording when clicked.
    private func updateStatusItem() {
        guard let statusItem, let button = statusItem.button else { return }
        let isRecording = recording.isRecording
        statusItem.length = isRecording ? NSStatusItem.variableLength : NSStatusItem.squareLength
        button.title = isRecording ? " " + recording.elapsedLabel : ""
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.imagePosition = isRecording ? .imageLeading : .imageOnly
        guard isRecording != (statusItem.menu == nil) else { return }

        button.image = NSImage(systemSymbolName: isRecording ? "stop.circle.fill" : "camera.viewfinder",
                               accessibilityDescription: isRecording ? "Stop recording" : AppInfo.name)
        button.image?.isTemplate = true
        button.toolTip = isRecording ? "Stop recording" : nil
        button.target = self
        button.action = #selector(stopRecording)
        // A status item with a menu opens it whatever the action says.
        if isRecording { statusItem.menu = nil } else { rebuildStatusMenu() }
    }

    @objc private func stopRecording() {
        recording.stop()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        for action in GlobalAction.allCases {
            let item = NSMenuItem(title: action.title, action: #selector(menuActionSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            // Shown for discoverability; the Carbon registration is what actually fires them.
            item.badge = NSMenuItemBadge(string: bindings.hotkey(for: action).displayString)
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let recentItem = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
        recentItem.submenu = NSMenu()
        menu.addItem(recentItem)
        recentMenuItem = recentItem

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        // A direct route to the recorders, rather than expecting people to go hunting for the tab.
        let shortcutsItem = NSMenuItem(title: "Keyboard Shortcuts…", action: #selector(openShortcuts), keyEquivalent: "")
        shortcutsItem.target = self
        menu.addItem(shortcutsItem)

        let setupItem = NSMenuItem(title: "Set Up \(AppInfo.name)…", action: #selector(openSetup), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)

        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit \(AppInfo.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    /// Rebuilt each time the menu opens, so the list is never stale.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        rebuildRecentMenu()
    }

    private func rebuildRecentMenu() {
        guard let recentMenuItem else { return }
        let submenu = NSMenu()

        let recents = Array(history.entries.prefix(12))
        if recents.isEmpty {
            let empty = NSMenuItem(title: "Nothing yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        } else {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short

            for entry in recents {
                let item = NSMenuItem(
                    title: "\(entry.modeName) · \(formatter.string(from: entry.createdAt))",
                    action: #selector(recentSelected(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = entry.id.uuidString
                item.badge = NSMenuItemBadge(string: entry.detailLabel)
                if let thumbnail = history.thumbnailImage(for: entry) {
                    thumbnail.size = NSSize(width: 32, height: 32 * thumbnail.size.height / max(1, thumbnail.size.width))
                    item.image = thumbnail
                }
                submenu.addItem(item)
            }

            submenu.addItem(.separator())
            let clear = NSMenuItem(title: "Clear History", action: #selector(clearHistory), keyEquivalent: "")
            clear.target = self
            submenu.addItem(clear)
        }

        recentMenuItem.submenu = submenu
    }

    /// Re-showing the preview is also how a past capture gets its quick actions back.
    @objc private func recentSelected(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let entry = history.entries.first(where: { $0.id.uuidString == raw })
        else { return }

        guard let result = history.load(entry) else {
            HUD.shared.show("That file is no longer there", style: .failure)
            history.remove(entry)
            return
        }
        if !result.isRecording { lastCapture = result }
        preview.show(result)
    }

    @objc private func clearHistory() {
        history.clear()
    }

    @objc private func menuActionSelected(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let action = GlobalAction(rawValue: raw) else { return }
        perform(action)
    }

    /// Opening the app while it is already running brings up Settings.
    ///
    /// macOS does not start a second copy: it sends the running one a reopen event. An accessory
    /// app has no window to unminiaturize and no document to open, so AppKit's default handling
    /// does nothing whatsoever — double-clicking Snapper in the Applications folder appeared to be
    /// broken. Settings is the only thing there is to show.
    public func applicationShouldHandleReopen(_ sender: NSApplication,
                                              hasVisibleWindows: Bool) -> Bool {
        if setup.isShowing {
            // First-run setup is the one thing that should not be buried by this.
            setup.show()
        } else {
            settingsWindow.show(tab: .general)
        }
        // Handled here. Returning true would hand back to AppKit's default, which for an app with
        // no visible windows and no documents is a no-op.
        return false
    }

    @objc private func openSettings() {
        settingsWindow.show(tab: .general)
    }

    @objc private func openShortcuts() {
        settingsWindow.show(tab: .shortcuts)
    }

    @objc private func openSetup() {
        setup.show()
    }

    /// Rebuilt so the badges show the shortcuts that are actually bound now.
    private func rebuildStatusMenu() {
        // Left off while recording, when a click stops it; put back, freshly built, afterwards.
        guard !recording.isRecording else { return }
        let menu = buildMenu()
        menu.delegate = self
        statusItem?.menu = menu
    }
}
