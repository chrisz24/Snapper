import Foundation
import SnapperKit

enum FilenameTests {
    /// 2026-08-21 14:09:05 UTC, read in UTC, so formatting is deterministic. Left in the machine's
    /// own zone, the date rolled over to the 22nd anywhere from UTC+10 and the suite failed there.
    private static var context: FilenameContext {
        var c = FilenameContext(date: Date(timeIntervalSince1970: 1_787_321_345),
                                timeZone: TimeZone(identifier: "UTC")!)
        c.pixelWidth = 800
        c.pixelHeight = 600
        c.modeName = "Screenshot"
        return c
    }

    static func run() {
        Harness.suite("FilenameTemplate") {
            Harness.test("expands the default template") {
                let name = FilenameTemplate.render(FilenameTemplate.defaultTemplate, context: context)
                Harness.expectEqual(name, "Screenshot 2026-08-21 at 14.09.05")
                Harness.expect(!name.contains(":"), "colons are illegal in filenames")
            }

            Harness.test("reads the date in the context's time zone") {
                var c = context
                c.timeZone = TimeZone(identifier: "Australia/Sydney")!
                let name = FilenameTemplate.render("{datetime}", context: c)
                Harness.expectEqual(name, "2026-08-22 00.09.05")
            }

            Harness.test("expands dimension and mode tokens") {
                Harness.expectEqual(FilenameTemplate.render("{mode} {w}x{h}", context: context), "Screenshot 800x600")
            }

            Harness.test("an empty {app} token does not leave a double space") {
                var c = context
                c.appName = nil
                Harness.expectEqual(FilenameTemplate.render("Shot {app} end", context: c), "Shot end")
            }

            Harness.test("replaces path-breaking characters") {
                var c = context
                c.appName = "Safari/Tech: Preview"
                Harness.expectEqual(FilenameTemplate.render("{app}", context: c), "Safari-Tech- Preview")
            }

            Harness.test("never produces a hidden file") {
                Harness.expect(!FilenameTemplate.sanitize("...hidden").hasPrefix("."))
            }

            Harness.test("a dot behind leading whitespace is still not left leading") {
                Harness.expectEqual(FilenameTemplate.sanitize(" .hidden"), "hidden")
                Harness.expectEqual(FilenameTemplate.sanitize(" . .x"), "x")
                var c = context
                c.appName = nil
                let name = FilenameTemplate.render("{app} .{w}", context: c)
                Harness.expect(!name.hasPrefix("."), "got \(name)")
            }

            Harness.test("a template that renders to nothing but dots falls back to a real name") {
                let name = FilenameTemplate.render(" ..", context: context)
                Harness.expect(name.hasPrefix("Screenshot "), "got \(name)")
            }

            Harness.test("an overlong name is cut to fit, on a character boundary") {
                let long = String(repeating: "é", count: 300)   // two bytes each
                let name = FilenameTemplate.sanitize(long)
                Harness.expect(name.utf8.count <= FilenameTemplate.maximumBasenameBytes,
                               "\(name.utf8.count) bytes")
                Harness.expect(name.allSatisfy { $0 == "é" }, "a character was split")
            }

            Harness.test("falls back to a real name when the template renders empty") {
                let name = FilenameTemplate.render("{app}", context: context)
                Harness.expect(!name.isEmpty)
                Harness.expect(name.hasPrefix("Screenshot "), "got \(name)")
            }

            Harness.test("appends Finder-style counters on collision") {
                let taken: Set<String> = ["/tmp/Shot.png", "/tmp/Shot 2.png"]
                let url = FilenameTemplate.uniqueURL(
                    directory: URL(fileURLWithPath: "/tmp"), basename: "Shot", fileExtension: "png",
                    exists: { taken.contains($0.path) }
                )
                Harness.expectEqual(url.lastPathComponent, "Shot 3.png")
            }

            Harness.test("uses the plain name when nothing is in the way") {
                let url = FilenameTemplate.uniqueURL(
                    directory: URL(fileURLWithPath: "/tmp"), basename: "Shot", fileExtension: "png",
                    exists: { _ in false }
                )
                Harness.expectEqual(url.lastPathComponent, "Shot.png")
            }
        }
    }
}
