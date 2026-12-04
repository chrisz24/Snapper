import AVFoundation
import AppKit

/// `--recording-test`: records part of the screen for real, pauses, and checks what comes out.
/// `--recording-demo [seconds]`: the picker and everything after it, for looking at by hand.
@MainActor
enum RecordingSelfTest {
    /// Settings of their own rather than the user's put back afterwards, as these modes are long
    /// enough to be killed halfway, and then nothing is put back.
    private static func throwawaySettings() -> SettingsStore {
        let suite = "\(AppInfo.bundleIdentifier).recording-test"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(defaults: defaults)
        settings.stopPersisting()
        return settings
    }

    static func run() async -> Int32 {
        let settings = throwawaySettings()
        var failures = 0
        func check(_ label: String, _ passed: Bool, _ detail: String = "") {
            print("  \(passed ? "\u{001B}[32m✓" : "\u{001B}[31m✗")\u{001B}[0m \(label)\(detail.isEmpty ? "" : " — \(detail)")")
            if !passed { failures += 1 }
        }
        print("\n\u{001B}[1mRecording self-test\u{001B}[0m")
        guard PermissionsChecker.hasScreenRecordingAccess else {
            check("Screen Recording permission", false, "grant it in System Settings, then re-run")
            return 1
        }
        guard let screen = NSScreen.main, let display = DisplayLocator.displayID(for: screen) else { return 1 }

        let folder = AppInfo.supportDirectory.appendingPathComponent("SelfTest", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        settings.saveDirectoryPath = folder.path
        settings.autoSaveToDisk = true
        settings.autoCopyToClipboard = false
        settings.recordingCountdown = 0
        settings.recordingSystemAudio = true
        settings.recordingMicrophoneID = RecordingMicrophones.available().first?.uniqueID
        settings.recordingFullResolution = true

        let area = CGRect(x: screen.frame.minX + 100, y: screen.frame.minY + 100, width: 641, height: 400)
        for format in RecordingFormat.allCases {
            settings.recordingFormat = format
            let coordinator = RecordingCoordinator(settings: settings)
            var result: CaptureResult?
            var problem: String?
            coordinator.onRecorded = { result = $0 }
            coordinator.onError = { problem = $0 }
            coordinator.begin(.area(displayID: display, rect: area))
            for _ in 0..<100 where !coordinator.isRecording && problem == nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            check("\(format.displayName): recording starts", coordinator.isRecording, problem ?? "")
            guard coordinator.isRecording else { continue }
            try? await Task.sleep(for: .seconds(2))
            coordinator.debugPauseOrResume()
            try? await Task.sleep(for: .seconds(2))
            coordinator.debugPauseOrResume()
            try? await Task.sleep(for: .seconds(1))
            await coordinator.stopAndWait()

            guard let result else {
                check("\(format.displayName): produces a file", false, problem ?? "no result and no error")
                continue
            }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: result.fileURL.path)[.size] as? Int) ?? 0
            check("\(format.displayName): produces a file", bytes > 0 && result.fileURL.pathExtension == format.fileExtension, "\(result.fileURL.path), \(bytes / 1024) KB")
            check("\(format.displayName): the pause is left out", abs((result.duration ?? 0) - 3) < 0.6,
                  String(format: "%.2f s", result.duration ?? 0))
            check("\(format.displayName): has the area's shape",
                  abs(result.pointSize.width / result.pointSize.height - area.width / area.height) < 0.02,
                  "\(result.image.width) × \(result.image.height)")
            if format == .mp4 {
                let audio = try? await AVURLAsset(url: result.fileURL).loadTracks(withMediaType: .audio)
                check("Video: has one sound track", audio?.count == 1, "\(audio?.count ?? -1)")
            }
        }
        print("")
        return failures == 0 ? 0 : 1
    }

    static func demo(seconds: Double) async -> Int32 {
        let settings = throwawaySettings()
        let recording = RecordingCoordinator(settings: settings)
        let preview = PreviewController(settings: settings)
        let runner = QuickActionRunner(settings: settings)
        let editor = RecordingEditorController(settings: settings)
        settings.previewDuration = 0
        let show: (CaptureResult) -> Void = {
            print("\($0.fileURL.path) \($0.duration ?? 0)")
            preview.show($0, grabsKeys: false)
        }
        recording.onRecorded = show
        recording.onError = { print("error: \($0)") }
        editor.onEdited = { edited, _ in show(edited) }
        preview.onOpen = { editor.open($0) }
        preview.onAction = { runner.run($0, on: $1) }
        runner.onRequestMarkup = { editor.open($0) }
        if let i = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.count > i + 1 {
            let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            if let poster = try? await RecordingFinisher.poster(of: url),
               let duration = try? await AVURLAsset(url: url).load(.duration).seconds {
                show(CaptureResult(fileURL: url, image: poster, scale: 2, mode: .recording, isTemporary: false,
                                   duration: duration))
            }
        } else {
            recording.toggle()
        }
        try? await Task.sleep(for: .seconds(seconds))
        await recording.stopAndWait()
        return 0
    }
}
