import Foundation
import CoreGraphics
import SnapperKit

/// Recent Captures: what gets recorded, replaced and forgotten, and what is left on disk after.
enum HistoryTests {

    private struct Sandbox {
        let root: URL
        let support: URL
        let scratch: URL
        let saved: URL

        var thumbnails: URL { support.appendingPathComponent("Thumbnails", isDirectory: true) }

        func thumbnailCount() -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: thumbnails.path).count) ?? 0
        }
    }

    private static func makeSandbox() throws -> Sandbox {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapper-history-\(UUID().uuidString)", isDirectory: true)
        let sandbox = Sandbox(
            root: root,
            support: root.appendingPathComponent("Support", isDirectory: true),
            scratch: root.appendingPathComponent("Support/Scratch", isDirectory: true),
            saved: root.appendingPathComponent("Desktop", isDirectory: true)
        )
        for directory in [sandbox.support, sandbox.scratch, sandbox.saved] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return sandbox
    }

    private static func makeImage() throws -> CGImage {
        let context = try Harness.require(CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), "a bitmap context")
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        return try Harness.require(context.makeImage(), "a test image")
    }

    /// A capture whose file really exists, as every recorded capture's does.
    private static func capture(at url: URL, mode: CaptureMode = .region, temporary: Bool) throws -> CaptureResult {
        let image = try makeImage()
        try ImageWriter.write(image, to: url, format: .png, scale: 1)
        return CaptureResult(fileURL: url, image: image, scale: 1, mode: mode, isTemporary: temporary)
    }

    static func run() {
        Harness.suite("Recent Captures") {
            Harness.test("saving an unsaved capture replaces its entry instead of adding a dead one") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                let scratchURL = box.scratch.appendingPathComponent("Screenshot.png")
                let unsaved = try capture(at: scratchURL, temporary: true)

                try MainActor.assumeIsolated {
                    let store = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    store.record(unsaved, limit: 50)
                    Harness.expectEqual(box.thumbnailCount(), 1)

                    // Save As moves the scratch file.
                    let savedURL = box.saved.appendingPathComponent("Screenshot.png")
                    try FileManager.default.moveItem(at: scratchURL, to: savedURL)
                    var saved = unsaved
                    saved.fileURL = savedURL
                    saved.isTemporary = false
                    store.record(saved, limit: 50, replacing: scratchURL)

                    Harness.expectEqual(store.entries.map(\.fileURL), [savedURL])
                    Harness.expectEqual(box.thumbnailCount(), 1, "the replaced entry's thumbnail was left behind")
                }
            }

            Harness.test("a discarded capture is forgotten, thumbnail and all") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                let url = box.scratch.appendingPathComponent("Secret.png")
                let result = try capture(at: url, temporary: true)

                MainActor.assumeIsolated {
                    let store = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    store.record(result, limit: 50)
                    try? FileManager.default.removeItem(at: url)
                    store.remove(fileURL: url)

                    Harness.expect(store.entries.isEmpty)
                    Harness.expectEqual(box.thumbnailCount(), 0, "a thumbnail of the discarded capture survived")
                }
            }

            Harness.test("entries whose files have gone are dropped with their thumbnails") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                let kept = try capture(at: box.scratch.appendingPathComponent("Kept.png"), temporary: true)
                let pruned = try capture(at: box.scratch.appendingPathComponent("Pruned.png"), temporary: true)

                MainActor.assumeIsolated {
                    let store = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    store.record(kept, limit: 50)
                    store.record(pruned, limit: 50)
                    try? FileManager.default.removeItem(at: pruned.fileURL)   // as ScratchCleaner would

                    store.dropMissing()
                    Harness.expectEqual(store.entries.map(\.fileURL), [kept.fileURL])
                    Harness.expectEqual(box.thumbnailCount(), 1)
                }
            }

            Harness.test("a deleted save folder is not followed into the Trash") {
                let home = FileManager.default.homeDirectoryForCurrentUser
                Harness.expect(SettingsStore.isInTrash(home.appendingPathComponent(".Trash/Shots")))
                Harness.expect(SettingsStore.isInTrash(URL(fileURLWithPath: "/Volumes/Drive/.Trashes/501/Shots")))
                Harness.expect(!SettingsStore.isInTrash(home.appendingPathComponent("Pictures/Shots")))
            }

            Harness.test("a capture on a drive that is not plugged in is kept, not forgotten") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                var unplugged = try capture(at: box.saved.appendingPathComponent("Away.png"), temporary: false)
                unplugged.fileURL = URL(fileURLWithPath: "/Volumes/Snapper-Test-\(UUID().uuidString)/Away.png")

                MainActor.assumeIsolated {
                    let store = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    store.record(unplugged, limit: 50)
                    store.dropMissing()
                    Harness.expectEqual(store.entries.map(\.fileURL), [unplugged.fileURL])
                }
            }

            Harness.test("thumbnails nothing refers to are swept up when history loads") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                try FileManager.default.createDirectory(at: box.thumbnails, withIntermediateDirectories: true)
                let orphan = box.thumbnails.appendingPathComponent("\(UUID().uuidString).png")
                try Data([0]).write(to: orphan)

                MainActor.assumeIsolated {
                    _ = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    Harness.expect(!FileManager.default.fileExists(atPath: orphan.path))
                }
            }

            Harness.test("a capture reopened from scratch is still unsaved, and keeps its kind") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                let unsaved = try capture(at: box.scratch.appendingPathComponent("Window.png"),
                                          mode: .window, temporary: true)
                let saved = try capture(at: box.saved.appendingPathComponent("Saved.png"), temporary: false)

                MainActor.assumeIsolated {
                    let store = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    store.record(saved, limit: 50)
                    store.record(unsaved, limit: 50)

                    let reopened = store.entries.compactMap { store.load($0) }
                    let scratchCopy = reopened.first { $0.fileURL == unsaved.fileURL }
                    let savedCopy = reopened.first { $0.fileURL == saved.fileURL }
                    Harness.expectEqual(scratchCopy?.isTemporary, true)
                    Harness.expectEqual(scratchCopy?.mode, .window)
                    Harness.expectEqual(savedCopy?.isTemporary, false)
                }
            }

            Harness.test("one unreadable entry does not cost the rest of the history") {
                let box = try makeSandbox()
                defer { try? FileManager.default.removeItem(at: box.root) }
                let good = try capture(at: box.saved.appendingPathComponent("Good.png"), temporary: false)

                try MainActor.assumeIsolated {
                    let store = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    store.record(good, limit: 50)

                    let index = box.support.appendingPathComponent("history.json")
                    var raw = try Harness.require(
                        try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [Any],
                        "the saved index")
                    raw.append(["id": "not a uuid", "unexpected": true])
                    try JSONSerialization.data(withJSONObject: raw).write(to: index)

                    let reloaded = CaptureStore(directory: box.support, scratchDirectory: box.scratch)
                    Harness.expectEqual(reloaded.entries.map(\.fileURL), [good.fileURL])
                }
            }
        }
    }
}
