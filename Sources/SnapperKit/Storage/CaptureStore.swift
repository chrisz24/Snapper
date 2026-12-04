import Foundation
import AppKit

public struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var fileURL: URL
    public var thumbnailURL: URL?
    public var createdAt: Date
    public var modeName: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var scale: CGFloat
    /// Seconds, for a recording. Missing from screenshots and from histories written before 0.3.
    public var duration: TimeInterval?

    public var displayName: String { fileURL.lastPathComponent }

    /// A recording's length, or a screenshot's size.
    public var detailLabel: String {
        duration.map(RecordingGeometry.clockLabel) ?? dimensionsLabel
    }

    public var dimensionsLabel: String {
        "\(Int(CGFloat(pixelWidth) / scale)) × \(Int(CGFloat(pixelHeight) / scale))"
    }
}

/// Keeps recent captures reachable after their preview has gone.
@MainActor
public final class CaptureStore: ObservableObject {
    public static let shared = CaptureStore()

    @Published public private(set) var entries: [HistoryEntry] = []

    private let indexURL: URL
    private let thumbnailDirectory: URL
    /// Where unsaved captures live, so an entry reopened from the menu knows it is still one.
    private let scratchDirectory: URL
    private let thumbnailMaxEdge: CGFloat = 320

    public init(directory: URL? = nil, scratchDirectory: URL? = nil) {
        let directory = directory ?? AppInfo.supportDirectory
        self.indexURL = directory.appendingPathComponent("history.json")
        self.thumbnailDirectory = directory.appendingPathComponent("Thumbnails", isDirectory: true)
        self.scratchDirectory = scratchDirectory ?? directory.appendingPathComponent("Scratch", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbnailDirectory, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Recording

    /// Records a capture, replacing any entry for the same file — and for `previousURL`, when the
    /// capture has just moved there from somewhere else. Without that, saving an unsaved capture
    /// left its scratch entry behind as a dead duplicate that answered "no longer there".
    public func record(_ result: CaptureResult, limit: Int, replacing previousURL: URL? = nil) {
        // Captures still sitting in scratch are recorded too. With automatic saving off they are
        // the normal case, and leaving them out would make every unsaved capture unreachable the
        // moment its preview expired. `ScratchCleaner` ages them out, and `dropMissing()` removes
        // entries whose files have gone, so the index cannot go stale.
        let thumbnailURL = writeThumbnail(for: result)
        let entry = HistoryEntry(
            id: UUID(),
            fileURL: result.fileURL,
            thumbnailURL: thumbnailURL,
            createdAt: result.createdAt,
            modeName: CaptureCoordinator.modeName(for: result.mode),
            pixelWidth: result.image.width,
            pixelHeight: result.image.height,
            scale: result.scale,
            duration: result.duration
        )

        let replaced = Set([result.fileURL, previousURL].compactMap { $0?.standardizedFileURL })
        discard(entries.filter { replaced.contains($0.fileURL.standardizedFileURL) })
        entries.insert(entry, at: 0)
        prune(to: limit)
        save()
    }

    public func remove(_ entry: HistoryEntry) {
        discard([entry])
        save()
    }

    /// Forgets whatever entry points at `url` — the capture was deleted or binned, and must stop
    /// appearing in the menu with a thumbnail of what the user just threw away.
    public func remove(fileURL url: URL) {
        let gone = entries.filter { $0.fileURL.standardizedFileURL == url.standardizedFileURL }
        guard !gone.isEmpty else { return }
        discard(gone)
        save()
    }

    public func clear() {
        discard(entries)
        save()
    }

    /// Drops entries whose files no longer exist — after the scratch folder has been pruned, or a
    /// file was deleted in Finder — along with their thumbnails.
    public func dropMissing() {
        let missing = entries.filter(Self.isGone)
        guard !missing.isEmpty else { return }
        discard(missing)
        save()
    }

    /// Rebuilds a capture from a history entry, re-reading the file from disk.
    public func load(_ entry: HistoryEntry) -> CaptureResult? {
        guard FileManager.default.fileExists(atPath: entry.fileURL.path) else { return nil }
        let mode = CaptureCoordinator.mode(named: entry.modeName)
        let image: CGImage, scale: CGFloat
        if mode == .recording {
            // The stored thumbnail is the first frame already, and is all that is ever shown of one.
            guard let poster = thumbnailImage(for: entry)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return nil }
            // So that its size in points still comes out as the recording's.
            (image, scale) = (poster, CGFloat(poster.width) * entry.scale / CGFloat(max(1, entry.pixelWidth)))
        } else {
            guard let loaded = try? ScreencaptureCLIEngine.loadImage(at: entry.fileURL) else { return nil }
            (image, scale) = loaded
        }

        // A file still in scratch is still unsaved. Treating it as saved offered Reveal in Finder
        // (which opened the hidden support folder), sent it to the Trash on delete, and made
        // markup write a second copy instead of updating the working one.
        let scratch = scratchDirectory.standardizedFileURL.path + "/"
        let isTemporary = entry.fileURL.standardizedFileURL.path.hasPrefix(scratch)

        return CaptureResult(
            fileURL: entry.fileURL,
            image: image,
            scale: scale,
            mode: mode,
            createdAt: entry.createdAt,
            isTemporary: isTemporary,
            duration: entry.duration
        )
    }

    public func thumbnailImage(for entry: HistoryEntry) -> NSImage? {
        guard let url = entry.thumbnailURL else { return nil }
        return NSImage(contentsOf: url)
    }

    // MARK: - Persistence

    private func prune(to limit: Int) {
        guard entries.count > limit, limit > 0 else { return }
        discard(Array(entries.suffix(from: limit)))
    }

    /// Removes entries and the thumbnails that belong to them. Every path that drops an entry goes
    /// through here: dropping one without its thumbnail is how copies of discarded and
    /// pre-redaction captures used to pile up in Thumbnails, surviving even Clear History.
    private func discard(_ dropped: [HistoryEntry]) {
        guard !dropped.isEmpty else { return }
        let ids = Set(dropped.map(\.id))
        for entry in dropped {
            if let thumbnailURL = entry.thumbnailURL {
                try? FileManager.default.removeItem(at: thumbnailURL)
            }
        }
        entries.removeAll { ids.contains($0.id) }
    }

    /// Whether an entry's file is really gone, rather than on a drive that is not plugged in or a
    /// server that is not mounted right now. Those come back, and their history should be there
    /// when they do — not wiped by a check that happened to run while the laptop was undocked.
    nonisolated static func isGone(_ entry: HistoryEntry) -> Bool {
        let url = entry.fileURL.standardizedFileURL
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        let components = url.pathComponents   // "/", "Volumes", "<name>", …
        if components.count > 2, components[1] == "Volumes" {
            let volume = "/Volumes/" + components[2]
            return FileManager.default.fileExists(atPath: volume)
        }
        return true
    }

    /// Deletes thumbnails no entry refers to — left behind by earlier versions, or by a crash
    /// between writing a thumbnail and saving the index.
    private func removeOrphanedThumbnails() {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: thumbnailDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        let referenced = Set(entries.compactMap { $0.thumbnailURL?.standardizedFileURL.lastPathComponent })
        for file in files where !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func writeThumbnail(for result: CaptureResult) -> URL? {
        let longestEdge = CGFloat(max(result.image.width, result.image.height))
        guard longestEdge > 0 else { return nil }

        let factor = min(1, thumbnailMaxEdge / longestEdge)
        let image: CGImage
        if factor < 1, let scaled = TextRecognizer.upscale(result.image, by: factor) {
            image = scaled
        } else {
            image = result.image
        }

        let url = thumbnailDirectory.appendingPathComponent("\(UUID().uuidString).png")
        guard let data = ImageWriter.pngData(image) else { return nil }
        try? data.write(to: url)
        return url
    }

    private func load() {
        defer { removeOrphanedThumbnails() }
        guard let data = try? Data(contentsOf: indexURL) else { return }

        // Decoded entry by entry, so one unreadable record costs that record rather than the whole
        // history — the next save would otherwise have overwritten everything with an empty list.
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return }
        let decoder = JSONDecoder()
        let decoded = raw.compactMap { element -> HistoryEntry? in
            guard let elementData = try? JSONSerialization.data(withJSONObject: element) else { return nil }
            return try? decoder.decode(HistoryEntry.self, from: elementData)
        }
        entries = decoded
        // Files the user deleted or moved elsewhere should not linger as dead menu items.
        let missing = entries.filter(Self.isGone)
        discard(missing)
        if entries.count != raw.count { save() }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
