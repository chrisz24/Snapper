import AppKit
import SwiftUI

@MainActor
final class RecordingControlsModel: ObservableObject {
    enum Phase: Equatable { case countdown(Int), recording, paused, finishing }

    @Published var phase = Phase.recording
    @Published var elapsed: TimeInterval = 0

    var onStop: () -> Void = {}
    var onPauseResume: () -> Void = {}
    var onRestart: () -> Void = {}
    var onDiscard: () -> Void = {}
}

/// The strip that stays up while recording. It is left out of the recording itself.
struct RecordingControlsView: View {
    @ObservedObject var model: RecordingControlsModel

    var body: some View {
        HStack(spacing: 4) {
            status
                .frame(width: 96, alignment: .leading)
                .padding(.leading, 6)
            button("stop.fill", "Stop and keep the recording", tint: .red, action: model.onStop)
                .disabled(!isLive)
            button(model.phase == .paused ? "play.fill" : "pause.fill",
                   model.phase == .paused ? "Resume" : "Pause", action: model.onPauseResume)
                .disabled(!isLive)
            button("arrow.counterclockwise", "Start again", action: model.onRestart)
                .disabled(!isLive)
            // The way out of a countdown, too.
            button("trash", isLive ? "Stop and throw it away" : "Cancel", action: model.onDiscard)
                .disabled(model.phase == .finishing)
        }
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .padding(4)
        .fixedSize()
    }

    private var isLive: Bool { model.phase == .recording || model.phase == .paused }

    private var status: some View {
        HStack(spacing: 7) {
            switch model.phase {
            case .countdown(let seconds):
                Text("Starts in \(seconds)")
            case .finishing:
                ProgressView().controlSize(.small)
                Text("Finishing")
            case .recording, .paused:
                Circle().fill(model.phase == .paused ? Color.secondary : .red).frame(width: 9, height: 9)
                Text(RecordingGeometry.clockLabel(model.elapsed))
                    .monospacedDigit()
                    .accessibilityLabel(model.phase == .paused ? "Paused" : "Recording")
                    .accessibilityValue(RecordingGeometry.clockLabel(model.elapsed))
            }
        }
        .font(.system(size: 12.5, weight: .medium))
    }

    private func button(_ symbol: String, _ label: String, tint: Color = .primary,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The countdown's big number.
struct RecordingCountdownView: View {
    @ObservedObject var model: RecordingControlsModel

    var body: some View {
        if case .countdown(let seconds) = model.phase {
            Text("\(seconds)")
                .font(.system(size: 64, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(width: 120, height: 120)
                .background(.black.opacity(0.6), in: Circle())
        } else {
            Color.clear.frame(width: 120, height: 120)
        }
    }
}

/// Marks the edge of the area being recorded, from just outside it.
final class RecordingBorderView: NSView {
    static let width: CGFloat = 3

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: Self.width / 2, dy: Self.width / 2))
        path.lineWidth = Self.width
        NSColor.systemRed.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}
