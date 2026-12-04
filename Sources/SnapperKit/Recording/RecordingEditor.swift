import AVFoundation
import AppKit
import SwiftUI

/// Plays a recording with a trim bar under it.
@MainActor
final class RecordingEditorModel: ObservableObject {
    static let shortest: TimeInterval = 0.2

    let url: URL
    let duration: TimeInterval
    let player: AVPlayer
    @Published var start: TimeInterval = 0
    @Published var end: TimeInterval
    @Published var position: TimeInterval = 0
    @Published var isPlaying = false
    @Published var hasSound = false
    @Published var removesSound = false { didSet { player.isMuted = removesSound } }
    @Published var frames: [CGImage] = []
    /// What is being written, while it is.
    @Published var working: String?

    private var observer: Any?

    init(url: URL, duration: TimeInterval) {
        self.url = url
        self.duration = duration
        end = duration
        player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.played(to: time.seconds) }
        }
        Task { await load() }
    }

    func close() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    var isTrimmed: Bool { start > 0.01 || end < duration - 0.01 }
    var hasEdits: Bool { isTrimmed || (removesSound && hasSound) }

    private func load() async {
        let asset = AVURLAsset(url: url)
        hasSound = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 200, height: 120)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let count = 12
        for index in 0..<count {
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { frames.append(image) }
        }
    }

    private func played(to time: TimeInterval) {
        guard isPlaying else { return }
        position = min(time, end)
        if time >= end - 0.01 { pause() }
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        if position >= end - 0.05 || position < start { seek(to: start) }
        isPlaying = true
        player.play()
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func seek(to time: TimeInterval) {
        position = min(max(time, 0), duration)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Dragging an end shows the frame it is at.
    func setStart(_ time: TimeInterval) {
        pause()
        start = min(max(0, time), end - min(Self.shortest, duration))
        seek(to: start)
    }

    func setEnd(_ time: TimeInterval) {
        pause()
        end = max(min(duration, time), start + min(Self.shortest, duration))
        seek(to: end)
    }
}

struct RecordingEditorView: View {
    @ObservedObject var model: RecordingEditorModel
    let onCancel: () -> Void
    let onGIF: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            RecordingPlayerView(player: model.player)
                .background(.black)
                .onTapGesture { model.togglePlay() }
                .accessibilityLabel("Recording")

            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button { model.togglePlay() } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
                    .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                    RecordingTrimBar(model: model).frame(height: 48)
                }
                HStack(spacing: 10) {
                    Text(summary).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    if let working = model.working {
                        ProgressView().controlSize(.small)
                        Text(working).foregroundStyle(.secondary)
                    }
                    if model.hasSound { Toggle("Remove sound", isOn: $model.removesSound) }
                    Button("Make a GIF", action: onGIF)
                        .help("Makes a GIF of the part between the handles, and leaves the video as it is")
                    Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                    Button("Done", action: onDone).keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .disabled(model.working != nil)
        }
        .frame(minWidth: 640, minHeight: 400)
    }

    private var summary: String {
        func label(_ time: TimeInterval) -> String {
            RecordingGeometry.clockLabel(time) + String(format: ".%d", Int(time * 10) % 10)
        }
        return model.isTrimmed
            ? "\(label(model.end - model.start)) of \(label(model.duration))"
            : label(model.duration)
    }
}

/// A strip of frames with a handle at each end of what is kept.
private struct RecordingTrimBar: View {
    @ObservedObject var model: RecordingEditorModel
    private let handle: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - handle * 2)
            let x = { (time: TimeInterval) in handle + width * CGFloat(time / max(0.001, model.duration)) }
            let time = { (x: CGFloat) in Double((x - handle) / width) * model.duration }
            let height = geometry.size.height

            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(Array(model.frames.enumerated()), id: \.offset) { _, image in
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: width / 12, height: height).clipped()
                    }
                }
                .frame(width: width, height: height, alignment: .leading)
                .background(.quaternary)
                .offset(x: handle)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    model.pause()
                    model.seek(to: min(max(time(value.location.x + handle), model.start), model.end))
                })

                // What is being cut away.
                Rectangle().fill(.black.opacity(0.6))
                    .frame(width: max(0, x(model.start) - handle), height: height).offset(x: handle)
                    .allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.6))
                    .frame(width: max(0, handle + width - x(model.end)), height: height).offset(x: x(model.end))
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.yellow, lineWidth: 3)
                    .frame(width: x(model.end) - x(model.start) + handle * 2, height: height)
                    .offset(x: x(model.start) - handle)
                    .allowsHitTesting(false)

                Rectangle().fill(.white).frame(width: 2, height: height)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .offset(x: x(min(max(model.position, model.start), model.end)) - 1)
                    .allowsHitTesting(false)

                grip("chevron.compact.left", label: "Start", value: model.start, at: x(model.start) - handle,
                     height: height, set: { model.setStart(time($0 + handle / 2)) },
                     nudge: { model.setStart(model.start + $0) })
                grip("chevron.compact.right", label: "End", value: model.end, at: x(model.end),
                     height: height, set: { model.setEnd(time($0 - handle / 2)) },
                     nudge: { model.setEnd(model.end + $0) })
            }
            .coordinateSpace(name: "trim")
        }
    }

    private func grip(_ symbol: String, label: String, value: TimeInterval, at x: CGFloat, height: CGFloat,
                      set: @escaping (CGFloat) -> Void, nudge: @escaping (TimeInterval) -> Void) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: handle, height: height)
            .background(.yellow, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle().inset(by: -4))
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim"))
                .onChanged { set($0.location.x) })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(RecordingGeometry.clockLabel(value))
            .accessibilityAdjustableAction { direction in nudge(direction == .increment ? 0.5 : -0.5) }
    }
}

private struct RecordingPlayerView: NSViewRepresentable {
    let player: AVPlayer

    final class LayerView: NSView {
        init(player: AVPlayer) {
            super.init(frame: .zero)
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            self.layer = layer
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    func makeNSView(context: Context) -> LayerView { LayerView(player: player) }
    func updateNSView(_ view: LayerView, context: Context) {}
}

/// Hosts the trim window.
@MainActor
public final class RecordingEditorController: NSObject, NSWindowDelegate {
    private let settings: SettingsStore
    private var window: NSWindow?
    private var model: RecordingEditorModel?

    /// A new version of a recording, and the file it replaces if it replaces one.
    public var onEdited: ((_ edited: CaptureResult, _ replacing: URL?) -> Void)?
    public var debugWindow: NSWindow? { window }

    public init(settings: SettingsStore) {
        self.settings = settings
        super.init()
    }

    public func open(_ result: CaptureResult) {
        close()
        let model = RecordingEditorModel(url: result.fileURL, duration: result.duration ?? 0)
        self.model = model

        let view = RecordingEditorView(
            model: model,
            onCancel: { [weak self] in self?.close() },
            onGIF: { [weak self] in self?.run("Making a GIF", on: model) { try await Self.makeGIF(result, model) } },
            onDone: { [weak self] in
                guard model.hasEdits else { self?.close(); return }
                self?.run("Trimming", on: model) { try await Self.trim(result, model) }
            })

        let available = (DisplayLocator.screenUnderPointer ?? NSScreen.main)?.visibleFrame.size
            ?? CGSize(width: 1280, height: 800)
        let controls: CGFloat = 116
        let points = result.pointSize
        let factor = min(1, available.width * 0.8 / points.width, (available.height * 0.85 - controls) / points.height)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: max(680, points.width * factor),
                                height: max(440, points.height * factor + controls)),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Trim — \(result.fileURL.lastPathComponent)"
        window.contentView = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window

        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Closing without Done changes nothing: unlike markup, a cut throws part of the capture away.
    public func close() {
        guard let window else { return }
        self.window = nil
        model?.close()
        model = nil
        window.delegate = nil
        window.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }

    private func run(_ label: String, on model: RecordingEditorModel,
                     _ work: @escaping @MainActor () async throws -> (CaptureResult, URL?)) {
        model.pause()
        model.working = label
        Task { @MainActor in
            do {
                let (edited, replaced) = try await work()
                // Closed meanwhile: what was made is still handed over, as it already exists.
                if self.model === model { self.close() }
                self.onEdited?(edited, replaced)
            } catch {
                model.working = nil
                HUD.shared.show(error.localizedDescription, style: .failure, duration: 3)
            }
        }
    }

    private static func makeGIF(_ result: CaptureResult, _ model: RecordingEditorModel) async throws -> (CaptureResult, URL?) {
        let destination = FilenameTemplate.uniqueURL(
            directory: AppInfo.scratchDirectory,
            basename: result.fileURL.deletingPathExtension().lastPathComponent,
            fileExtension: RecordingFormat.gif.fileExtension)
        let range = model.start...model.end
        try await RecordingFinisher.makeGIF(from: result.fileURL, to: destination,
                                            scale: try await pixelsPerPoint(result), range: range)
        var gif = result
        gif.fileURL = destination
        gif.image = try await RecordingFinisher.poster(of: destination)
        gif.scale = 1
        gif.isTemporary = true
        gif.duration = range.upperBound - range.lowerBound
        gif.createdAt = Date()
        return (gif, nil)
    }

    private static func trim(_ result: CaptureResult, _ model: RecordingEditorModel) async throws -> (CaptureResult, URL?) {
        // One still in scratch is a working copy and is replaced. One already saved is the user's,
        // so it is left alone and the cut version becomes a capture of its own.
        let destination = result.isTemporary ? result.fileURL : FilenameTemplate.uniqueURL(
            directory: AppInfo.scratchDirectory,
            basename: result.fileURL.deletingPathExtension().lastPathComponent + " trimmed",
            fileExtension: result.fileURL.pathExtension)
        let range = model.start...model.end
        try await RecordingFinisher.trim(result.fileURL, from: range.lowerBound, to: range.upperBound,
                                         removingSound: model.removesSound, into: destination)
        var trimmed = result
        trimmed.scale = try await pixelsPerPoint(result)
        trimmed.fileURL = destination
        trimmed.image = try await RecordingFinisher.poster(of: destination)
        trimmed.isTemporary = true
        trimmed.duration = range.upperBound - range.lowerBound
        return (trimmed, result.isTemporary ? result.fileURL : nil)
    }

    /// A recording reopened from history carries a small picture and the scale that goes with it,
    /// so the movie's own scale comes from its size.
    private static func pixelsPerPoint(_ result: CaptureResult) async throws -> CGFloat {
        guard let track = try await AVURLAsset(url: result.fileURL).loadTracks(withMediaType: .video).first
        else { return result.scale }
        return max(1, try await track.load(.naturalSize).width / max(1, result.pointSize.width))
    }
}
