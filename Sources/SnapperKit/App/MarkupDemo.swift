import AppKit
import Foundation

/// Opens the markup editor on a stand-in capture and holds it, so its appearance can be inspected.
///
///     dist/Snapper.app/Contents/MacOS/Snapper --markup-demo [seconds] [--tool place] [--samples | --gallery] [--background]
///
/// The editor is otherwise only reachable from a quick action on a real capture, which makes it the
/// one window in the app that could not be looked at without taking a screenshot first.
@MainActor
public enum MarkupDemo {

    public static func run(seconds: Double, tool: MarkupTool) async -> Int32 {
        // A throwaway preferences domain: the demo picks a tool, and doing that through the real
        // store would leave the choice behind in the user's settings.
        let suite = "snapper.markup-demo.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults ?? .standard)
        settings.lastMarkupTool = tool.rawValue

        guard let image = OCRSelfTest.renderPage(width: 720, height: 460) else {
            print("could not render a stand-in capture")
            return 1
        }
        let url = AppInfo.scratchDirectory.appendingPathComponent("markup-demo.png")
        try? ImageWriter.pngData(image, scale: 2)?.write(to: url)

        let result = CaptureResult(fileURL: url, image: image, scale: 2,
                                   mode: .region, isTemporary: true)
        let controller = MarkupWindowController(settings: settings)
        controller.open(result)
        try? await Task.sleep(for: .milliseconds(900))

        // Seeded so a rendering change can be looked at without drawing by hand.
        if CommandLine.arguments.contains("--samples"), let model = controller.debugModel {
            let widths: [CGFloat] = [2, 4, 8, 14]
            for (index, width) in widths.enumerated() {
                let y = 520 + CGFloat(index) * 90
                model.commit(MarkupElement(
                    tool: .arrow,
                    points: [CGPoint(x: 120, y: y), CGPoint(x: 620, y: y)],
                    color: .red, lineWidth: width))
            }
            try? await Task.sleep(for: .milliseconds(400))
        }

        // One of everything, for looking at every style at once.
        if CommandLine.arguments.contains("--gallery"), let model = controller.debugModel {
            addGallery(to: model)
            try? await Task.sleep(for: .milliseconds(400))
        }
        if CommandLine.arguments.contains("--background"), let model = controller.debugModel {
            model.toggleBackgroundPanel()
            try? await Task.sleep(for: .milliseconds(400))
        }

        guard let window = controller.debugWindow else {
            print("no markup window")
            return 1
        }
        print("TOOL \(tool.rawValue)")
        print("WINDOWID \(window.windowNumber)")
        print("SIZE \(Int(window.frame.width))x\(Int(window.frame.height))")
        fflush(stdout)

        try? await Task.sleep(for: .seconds(seconds))
        return 0
    }

    private static func addGallery(to model: MarkupModel) {
        let size = model.imageSize
        func style(_ edit: (inout MarkupStyle) -> Void) -> MarkupStyle {
            var style = MarkupStyle()
            style.shadow = true
            edit(&style)
            return style
        }
        func add(_ tool: MarkupTool, _ points: [(CGFloat, CGFloat)], _ color: MarkupColor, width: CGFloat = 8,
                 text: String = "", _ edit: (inout MarkupStyle) -> Void = { _ in }) {
            model.commit(MarkupElement(
                tool: tool, points: points.map { CGPoint(x: $0.0 * size.width, y: $0.1 * size.height) },
                color: color, lineWidth: width, text: text, style: style(edit)))
        }
        for (i, redaction) in MarkupStyle.Redaction.allCases.enumerated() {
            let x = 0.04 + CGFloat(i) * 0.15
            add(.redact, [(x, 0.6), (x + 0.13, 0.72)], .black) { $0.redaction = redaction }
        }
        add(.arrow, [(0.05, 0.1), (0.2, 0.25)], .red)
        add(.arrow, [(0.18, 0.1), (0.33, 0.25)], .orange) { $0.arrow = .straight }
        add(.arrow, [(0.31, 0.1), (0.4, 0.26), (0.46, 0.12)], .purple) { $0.arrow = .curved }
        add(.arrow, [(0.5, 0.1), (0.62, 0.25)], .blue) { $0.arrow = .double }
        add(.rectangle, [(0.66, 0.08), (0.76, 0.2)], .green)
        add(.filledRectangle, [(0.78, 0.08), (0.86, 0.2)], .pink)
        add(.ellipse, [(0.88, 0.08), (0.97, 0.2)], .yellow)
        for (i, text) in MarkupStyle.Text.allCases.enumerated() {
            add(.text, [(0.7, 0.9 - CGFloat(i) * 0.075)], .blue, width: 6, text: text.title) { $0.text = text }
        }
        for (i, counter) in MarkupStyle.Counter.allCases.enumerated() {
            add(.counter, [(0.1 + CGFloat(i) * 0.08, 0.38)], .red) { $0.counter = counter }
        }
        let wave: [(CGFloat, CGFloat)] = (0...24).map { (step: Int) -> (CGFloat, CGFloat) in
            let t = CGFloat(step)
            return (0.4 + t * 0.01, 0.38 + sin(t / 2) * 0.04)
        }
        add(.freehand, wave, .green)
        add(.highlight, [(0.04, 0.88), (0.35, 0.95)], .yellow)
        add(.spotlight, [(0.02, 0.04), (0.99, 0.75)], .black)
        add(.spotlight, [(0.0, 0.74), (0.99, 0.99)], .black)
    }
}
