import AVFoundation
import SwiftUI

/// The strip under the selection: what will be recorded, and how.
struct RecordingToolbar: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var model: RecordingSelectionModel
    let onWholeScreen: () -> Void
    let onRecord: () -> Void
    let onCancel: () -> Void

    @State private var microphones = RecordingMicrophones.available()

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) { Image(systemName: "xmark") }
                .help("Cancel (Esc)")
                .accessibilityLabel("Cancel")

            summary
                .frame(width: 190, alignment: .leading)

            Button(action: onWholeScreen) { Label("Whole Screen", systemImage: "display") }
                .help("Record everything on this display")

            Divider().frame(height: 20)

            Toggle(isOn: $settings.recordingSystemAudio) {
                Image(systemName: settings.recordingSystemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                    .frame(width: 20)
            }
            .toggleStyle(.button)
            .help(isGIF ? "GIFs have no sound" : "Record the sound your Mac is playing")
            .accessibilityLabel("Record the Mac's sound")
            .disabled(isGIF)

            microphoneMenu
            optionsMenu

            Picker("Format", selection: $settings.recordingFormat) {
                ForEach(RecordingFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            Button(action: onRecord) {
                // Colored by hand: a prominent button goes grey in a panel without the keyboard,
                // which is where this one often is.
                Label("Record", systemImage: "record.circle")
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .systemRed), in: Capsule())
                    .opacity(model.target == nil ? 0.4 : 1)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.target == nil)
            .help("Start recording (Return)")
        }
        .controlSize(.large)
        .padding(12)
        // Solid, as what is behind can be half light and half dark.
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
        .padding(4)
        .fixedSize()
    }

    private var isGIF: Bool { settings.recordingFormat == .gif }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 1) {
            switch model.choice {
            case .area(let rect, _):
                Text("Area").fontWeight(.semibold)
                Text(verbatim: "\(Int(rect.width)) × \(Int(rect.height))").monospacedDigit().foregroundStyle(.secondary)
            case .screen(let screen):
                Text("Whole screen").fontWeight(.semibold)
                Text(screen.localizedName).foregroundStyle(.secondary)
            case .window(let window):
                Text(window.app).fontWeight(.semibold)
                Text(verbatim: "Window, \(Int(window.frame.width)) × \(Int(window.frame.height))")
                    .monospacedDigit().foregroundStyle(.secondary)
            case nil:
                Text("Choose what to record").fontWeight(.semibold)
                Text("Drag an area or click a window").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11.5))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var microphoneMenu: some View {
        Menu {
            Button { settings.recordingMicrophoneID = nil } label: { check("No Microphone", settings.recordingMicrophoneID == nil) }
            Divider()
            if microphones.isEmpty { Text("None connected") }
            ForEach(microphones, id: \.uniqueID) { device in
                Button { choose(device) } label: {
                    check(device.localizedName, settings.recordingMicrophoneID == device.uniqueID)
                }
            }
        } label: {
            Image(systemName: usesMicrophone ? "mic.fill" : "mic.slash").frame(width: 20)
        }
        .menuStyle(.button)
        .fixedSize()
        .help(isGIF ? "GIFs have no sound" : "Choose a microphone")
        .accessibilityLabel("Microphone")
        .disabled(isGIF)
    }

    private var usesMicrophone: Bool {
        RecordingMicrophones.usable(settings.recordingMicrophoneID) != nil
    }

    private func choose(_ device: AVCaptureDevice) {
        Task { @MainActor in
            guard await RecordingMicrophones.requestAccess() else {
                onCancel()
                HUD.shared.show("Allow \(AppInfo.name) to use the microphone in System Settings", style: .failure, duration: 4)
                RecordingMicrophones.openSettings()
                return
            }
            settings.recordingMicrophoneID = device.uniqueID
        }
    }

    private var optionsMenu: some View {
        Menu {
            Toggle("Show the Pointer", isOn: $settings.recordingShowsPointer)
            Toggle("Highlight Clicks", isOn: $settings.recordingHighlightsClicks)
                .disabled(!settings.recordingShowsPointer)
            Divider()
            Picker("Countdown", selection: $settings.recordingCountdown) { RecordingChoices.countdowns }
            Picker("Frame Rate", selection: $settings.recordingFramesPerSecond) { RecordingChoices.frameRates }
            Picker("Resolution", selection: $settings.recordingFullResolution) { RecordingChoices.resolutions }
        } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 20)
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Pointer, countdown and quality")
        .accessibilityLabel("Recording options")
    }

    @ViewBuilder
    private func check(_ title: String, _ isOn: Bool) -> some View {
        if isOn { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

/// The choices the toolbar and Settings both offer.
enum RecordingChoices {
    @ViewBuilder static var countdowns: some View {
        Text("None").tag(0)
        ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
    }

    @ViewBuilder static var frameRates: some View {
        ForEach([15, 30, 60], id: \.self) { Text("\($0) per second").tag($0) }
    }

    @ViewBuilder static var resolutions: some View {
        Text("Full (Retina)").tag(true)
        Text("Standard, smaller files").tag(false)
    }
}

enum RecordingMicrophones {
    static func available() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                         position: .unspecified).devices
    }

    /// The chosen microphone, unless it has been unplugged or access to it taken away since.
    static func usable(_ id: String?) -> String? {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard let id, status != .denied, status != .restricted,
              available().contains(where: { $0.uniqueID == id }) else { return nil }
        return id
    }

    /// Asks the first time, and answers from the stored choice after that.
    static func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    @MainActor static func openSettings() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }
}
