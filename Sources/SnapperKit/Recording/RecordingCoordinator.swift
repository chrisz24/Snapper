import AppKit
import SwiftUI

/// Runs a recording from shortcut to finished file: choose, count down, record, finish.
@MainActor
public final class RecordingCoordinator {
    private enum Stage {
        case idle
        case choosing(RecordingSelectionController)
        case countingDown(Task<Void, Never>)
        case recording(ScreenRecorder)
        case finishing(Task<Void, Never>)
    }

    private let settings: SettingsStore
    private var stage = Stage.idle { didSet { onStateChange?() } }
    private var controls: RecordingControlsModel?
    private var panels: [NSPanel] = []
    private var ticker: Timer?
    private var activity: NSObjectProtocol?
    private var target: RecordingTarget?
    /// The app in front when recording was asked for, for the {app} filename token.
    private var frontmostApp: String?

    public var onRecorded: ((CaptureResult) -> Void)?
    public var onError: ((String) -> Void)?
    public var onPermissionNeeded: (() -> Void)?
    /// A recording began, ended, or moved on a second: the menu bar follows this.
    public var onStateChange: (() -> Void)?
    /// Recording is about to begin, so anything of Snapper's on screen should go.
    public var onWillRecord: (() -> Void)?

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    public var isRecording: Bool {
        if case .recording = stage { true } else { false }
    }

    /// Counting down, recording or finishing: anything that quitting would lose.
    public var isBusy: Bool {
        switch stage {
        case .idle, .choosing: false
        case .countingDown, .recording, .finishing: true
        }
    }

    public var elapsedLabel: String { RecordingGeometry.clockLabel(controls?.elapsed ?? 0) }

    /// The shortcut opens the picker, and pressed again stops whatever it started.
    public func toggle() {
        switch stage {
        case .idle: choose()
        case .choosing(let picker):
            picker.close()
            stage = .idle
        case .countingDown: abandon()
        case .recording: stop()
        case .finishing: break
        }
    }

    private func choose() {
        guard PermissionsChecker.hasScreenRecordingAccess else {
            onPermissionNeeded?()
            return
        }
        frontmostApp = NSWorkspace.shared.frontmostApplication?.localizedName
        let picker = RecordingSelectionController(settings: settings)
        picker.onCancel = { [weak self] in self?.stage = .idle }
        picker.onRecord = { [weak self] target in self?.begin(target) }
        stage = .choosing(picker)
        picker.show()
    }

    // MARK: - Recording

    /// Starts recording straight away, after the countdown if there is one.
    public func begin(_ target: RecordingTarget) {
        onWillRecord?()
        self.target = target
        let model = RecordingControlsModel()
        model.onStop = { [weak self] in self?.stop() }
        model.onPauseResume = { [weak self] in self?.pauseOrResume() }
        model.onRestart = { [weak self] in self?.restart() }
        model.onDiscard = { [weak self] in self?.abandon() }
        controls = model
        model.phase = .countdown(settings.recordingCountdown)
        showPanels(for: target, model: model)

        stage = .countingDown(Task { [weak self] in
            await self?.countDown(model: model, target: target)
        })
    }

    private func countDown(model: RecordingControlsModel, target: RecordingTarget) async {
        var countdownPanel: NSPanel?
        if settings.recordingCountdown > 0 {
            let panel = RecordingOverlayPanel(hosting: NSHostingView(rootView: RecordingCountdownView(model: model)),
                                              level: RecordingSelectionController.controlsLevel)
            panel.ignoresMouseEvents = true
            panel.setFrameOrigin(CGPoint(x: target.frame.midX - panel.frame.width / 2,
                                         y: target.frame.midY - panel.frame.height / 2))
            panel.orderFrontRegardless()
            countdownPanel = panel
            for second in stride(from: settings.recordingCountdown, to: 0, by: -1) {
                model.phase = .countdown(second)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { break }
            }
        }
        countdownPanel?.orderOut(nil)
        guard !Task.isCancelled else { return }

        let options = currentOptions()
        let recorder = ScreenRecorder(target: target, options: options, url: scratchURL())
        recorder.onInterrupted = { [weak self] error in self?.interrupted(recorder, error) }
        do {
            try await recorder.start(hiding: panels.map { CGWindowID($0.windowNumber) })
        } catch {
            guard !Task.isCancelled else { return }
            cleanUp()
            onError?("Could not start recording: \(error.localizedDescription)")
            return
        }
        guard !Task.isCancelled else {
            await recorder.discard()
            return
        }
        model.phase = .recording
        stage = .recording(recorder)
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled],
            reason: "Recording the screen")
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard case .recording(let recorder) = stage, let controls else { return }
        let before = elapsedLabel
        controls.elapsed = recorder.elapsed
        if elapsedLabel != before { onStateChange?() }
    }

    private func pauseOrResume() {
        guard case .recording(let recorder) = stage, let controls else { return }
        if controls.phase == .paused {
            recorder.resume()
            controls.phase = .recording
        } else {
            recorder.pause()
            controls.phase = .paused
        }
    }

    /// For `--recording-test`.
    func debugPauseOrResume() { pauseOrResume() }

    private func restart() {
        guard case .recording(let recorder) = stage, let target else { return }
        cleanUp()
        Task {
            await recorder.discard()
            self.begin(target)
        }
    }

    /// Stops without keeping anything.
    private func abandon() {
        switch stage {
        case .countingDown(let task): task.cancel()
        case .recording(let recorder): Task { await recorder.discard() }
        default: return
        }
        cleanUp()
    }

    public func stop() {
        guard case .recording(let recorder) = stage else { return }
        controls?.phase = .finishing
        ticker?.invalidate()
        stage = .finishing(Task { await self.finish(recorder) })
    }

    /// For quitting: ends whatever is going on, and waits until it is safely on disk.
    public func stopAndWait() async {
        if case .countingDown = stage { abandon() }
        stop()
        if case .finishing(let task) = stage { await task.value }
    }

    private func interrupted(_ recorder: ScreenRecorder, _ error: Error) {
        guard case .recording(let current) = stage, current === recorder else { return }
        // What there is so far is kept, and shown the same way as any other recording.
        NSLog("[Snapper] recording ended by itself: \(error.localizedDescription)")
        stop()
    }

    private func finish(_ recorder: ScreenRecorder) async {
        do {
            let duration = try await recorder.stop()
            let result = try await deliver(recorder.url, duration: duration, scale: recorder.scale,
                                           format: recorder.options.format)
            if settings.autoCopyToClipboard { ClipboardWriter.write(result) }
            cleanUp()
            onRecorded?(result)
        } catch {
            cleanUp()
            onError?(error.localizedDescription)
        }
    }

    private func deliver(_ source: URL, duration: TimeInterval, scale: CGFloat, format: RecordingFormat) async throws -> CaptureResult {
        var file = source
        var scale = scale
        switch format {
        case .mp4:
            // Failing to mix leaves both tracks as they were, which still plays.
            do { try await RecordingFinisher.mixAudio(of: source) } catch {
                NSLog("[Snapper] could not mix the recording's sound: \(error.localizedDescription)")
            }
        case .gif:
            let gif = source.deletingPathExtension().appendingPathExtension(format.fileExtension)
            do {
                try await RecordingFinisher.makeGIF(from: source, to: gif, scale: scale)
                try? FileManager.default.removeItem(at: source)
                file = gif
                scale = 1
            } catch {
                NSLog("[Snapper] could not make a GIF: \(error)")
                onError?("Could not make a GIF, so the recording was kept as a video.")
            }
        }

        let poster = try await RecordingFinisher.poster(of: file)
        let raw = CaptureResult(fileURL: file, image: poster, scale: scale, mode: .recording,
                                isTemporary: true, duration: duration)
        let captures = CaptureCoordinator(settings: settings)
        if settings.autoSaveToDisk {
            do { return try captures.persist(raw, frontmostApp: frontmostApp) } catch {
                onError?("Could not save to \(settings.saveDirectory.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (try? captures.rename(raw, frontmostApp: frontmostApp)) ?? raw
    }

    private func currentOptions() -> RecordingOptions {
        var options = RecordingOptions()
        options.format = settings.recordingFormat
        options.framesPerSecond = settings.recordingFramesPerSecond
        options.fullResolution = settings.recordingFullResolution
        options.showsPointer = settings.recordingShowsPointer
        options.highlightsClicks = settings.recordingHighlightsClicks
        options.systemAudio = settings.recordingSystemAudio
        options.microphoneID = RecordingMicrophones.usable(settings.recordingMicrophoneID)
        return options
    }

    private func scratchURL() -> URL {
        AppInfo.scratchDirectory
            .appendingPathComponent("\(CaptureCoordinator.unnamedPrefix)\(UUID().uuidString)")
            .appendingPathExtension(RecordingFormat.mp4.fileExtension)
    }

    // MARK: - Panels

    private func showPanels(for target: RecordingTarget, model: RecordingControlsModel) {
        let frame = target.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main

        // A window can wander off, and the edge of a whole screen is not worth marking.
        if case .area(_, let rect) = target, rect != screen?.frame {
            let outer = rect.insetBy(dx: -RecordingBorderView.width, dy: -RecordingBorderView.width)
            let border = RecordingOverlayPanel(frame: outer, level: RecordingSelectionController.overlayLevel)
            border.ignoresMouseEvents = true
            border.contentView = RecordingBorderView(frame: CGRect(origin: .zero, size: outer.size))
            border.orderFrontRegardless()
            panels.append(border)
        }

        let controls = RecordingOverlayPanel(hosting: NSHostingView(rootView: RecordingControlsView(model: model)),
                                             level: RecordingSelectionController.controlsLevel)
        controls.isMovableByWindowBackground = true
        controls.becomesKeyOnlyIfNeeded = true
        controls.setFrameOrigin(RecordingGeometry.controlsOrigin(
            size: controls.frame.size, target: frame, visible: screen?.visibleFrame ?? frame))
        controls.orderFrontRegardless()
        panels.append(controls)
    }

    private func cleanUp() {
        ticker?.invalidate()
        ticker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        controls = nil
        if case .idle = stage { return }
        stage = .idle
    }
}
