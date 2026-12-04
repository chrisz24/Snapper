import AVFoundation
import AppKit
import ScreenCaptureKit

/// Records one target to a movie file with ScreenCaptureKit.
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public enum Failure: LocalizedError {
        case targetGone
        public var errorDescription: String? { "What you chose to record is no longer on screen." }
    }

    private let target: RecordingTarget
    let options: RecordingOptions
    let url: URL
    private let queue = DispatchQueue(label: "snapper.recording", qos: .userInitiated)

    // Everything below is touched on `queue` only, once recording has begun.
    private var stream: SCStream?
    private var writer: RecordingWriter?
    private var heartbeat: DispatchSourceTimer?
    private var hasEnded = false

    /// Pixels per point of what was recorded.
    private(set) public var scale: CGFloat = 1

    /// Recording ended by itself: the window closed, the display went, macOS's own Stop button was
    /// used, or the disk filled up. Called on the main queue; what was recorded can still be had
    /// from `stop()`.
    public var onInterrupted: (@MainActor (Error) -> Void)?

    public init(target: RecordingTarget, options: RecordingOptions, url: URL) {
        self.target = target
        self.options = options
        self.url = url
    }

    /// - Parameter hiddenWindows: Snapper's own controls, left out of the picture. They must already
    ///   be on screen.
    public func start(hiding hiddenWindows: [CGWindowID]) async throws {
        let (filter, configuration) = try await makeConfiguration(hiding: hiddenWindows)

        var sources: [RecordingWriter.AudioSource] = []
        if options.capturesSystemAudio { sources.append(.system) }
        if options.capturesMicrophone { sources.append(.microphone) }
        let writer = try RecordingWriter(url: url, width: configuration.width, height: configuration.height,
                                         framesPerSecond: options.framesPerSecond, audio: sources)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        queue.sync {
            self.writer = writer
            self.stream = stream
        }
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if options.capturesSystemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            }
            if options.capturesMicrophone {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
            }
            try await stream.startCapture()
        } catch {
            queue.sync { writer.cancel() }
            throw error
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self, !self.hasEnded else { return }
            self.attempt { try writer.repeatLastFrameIfStill(at: Self.now) }
        }
        queue.sync { heartbeat = timer }
        timer.resume()
    }

    private func makeConfiguration(
        hiding hiddenWindows: [CGWindowID]
    ) async throws -> (SCContentFilter, SCStreamConfiguration) {
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // A window just put on screen takes a moment to be listed, and one that is missed here
        // would be in the whole recording.
        for _ in 0..<20 where !Set(hiddenWindows).isSubset(of: content.windows.map(\.windowID)) {
            try await Task.sleep(for: .milliseconds(50))
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }

        let configuration = SCStreamConfiguration()
        let filter: SCContentFilter
        let points: CGSize
        switch target {
        case .area(let displayID, let rect):
            guard let display = content.displays.first(where: { $0.displayID == displayID }),
                  let screen = await MainActor.run(body: {
                      NSScreen.screens.first { DisplayLocator.displayID(for: $0) == displayID }?.frame
                  })
            else { throw Failure.targetGone }
            let hidden = content.windows.filter { hiddenWindows.contains($0.windowID) }
            filter = SCContentFilter(display: display, excludingWindows: hidden)
            let source = RecordingGeometry.sourceRect(for: rect, on: screen)
            if source.size != screen.size { configuration.sourceRect = source }
            points = source.size
        case .window(let id, _):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw Failure.targetGone }
            filter = SCContentFilter(desktopIndependentWindow: window)
            configuration.ignoreShadowsSingleWindow = true
            configuration.includeChildWindows = true
            points = filter.contentRect.size
        }

        scale = options.fullResolution ? max(1, CGFloat(filter.pointPixelScale)) : 1
        (configuration.width, configuration.height) = RecordingGeometry.pixelSize(points: points, scale: scale)
        configuration.captureResolution = options.fullResolution ? .best : .nominal
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.framesPerSecond))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.itur_709
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.queueDepth = 8
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.showsCursor = options.showsPointer
        configuration.showMouseClicks = options.highlightsClicks && options.showsPointer
        configuration.capturesAudio = options.capturesSystemAudio
        // Snapper's shutter and the like are not part of what is being shown.
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.captureMicrophone = options.capturesMicrophone
        if options.capturesMicrophone { configuration.microphoneCaptureDeviceID = options.microphoneID }
        return (filter, configuration)
    }

    // MARK: - While recording

    private static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    public var elapsed: TimeInterval { queue.sync { writer?.elapsed(at: Self.now) ?? 0 } }
    public var isPaused: Bool { queue.sync { writer?.isPaused ?? false } }

    public func pause() {
        let now = Self.now
        queue.async { self.writer?.pause(at: now) }
    }

    public func resume() {
        let now = Self.now
        queue.async { self.writer?.resume(at: now) }
    }

    /// Ends the recording and returns its length.
    @discardableResult
    public func stop() async throws -> TimeInterval {
        let end = Self.now
        let (stream, writer) = halt()
        try? await stream?.stopCapture()
        guard let writer else { throw RecordingWriter.Failure.nothingRecorded }
        return try await writer.finish(at: end)
    }

    /// Ends the recording and throws it away.
    public func discard() async {
        let (stream, writer) = halt()
        try? await stream?.stopCapture()
        writer?.cancel()
    }

    /// After this no more samples reach the writer, so it can be used off the queue.
    private func halt() -> (SCStream?, RecordingWriter?) {
        queue.sync {
            hasEnded = true
            heartbeat?.cancel()
            heartbeat = nil
            defer { writer = nil; stream = nil }
            return (stream, writer)
        }
    }

    // MARK: - ScreenCaptureKit

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !hasEnded, let writer, sample.isValid, CMSampleBufferDataIsReady(sample) else { return }
        attempt {
            switch type {
            case .screen:
                // Idle and blank notices arrive as samples too, without a picture in them.
                guard let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                        as? [[SCStreamFrameInfo: Any]],
                      let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                      sample.imageBuffer != nil else { return }
                try writer.append(video: sample)
            case .audio: try writer.append(audio: sample, from: .system)
            case .microphone: try writer.append(audio: sample, from: .microphone)
            @unknown default: break
            }
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.interrupt(error) }
    }

    private func attempt(_ body: () throws -> Void) {
        do { try body() } catch { interrupt(error) }
    }

    private func interrupt(_ error: Error) {
        guard !hasEnded else { return }
        hasEnded = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.onInterrupted?(error) }
        }
    }
}
