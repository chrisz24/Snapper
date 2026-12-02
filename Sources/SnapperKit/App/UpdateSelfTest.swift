import Foundation

/// Live check of the update feed, so a release can be verified from the command line rather than by
/// waiting to see whether anyone gets prompted:
///
///     dist/Snapper.app/Contents/MacOS/Snapper --update-check
///
/// Reads the same feed Sparkle does. It needs no permissions, and installs and changes nothing.
public enum UpdateSelfTest {

    public struct Item: Equatable {
        public let version: String
        public let build: String
        public let isBeta: Bool
        public let isSigned: Bool

        public init(version: String, build: String, isBeta: Bool, isSigned: Bool) {
            self.version = version
            self.build = build
            self.isBeta = isBeta
            self.isSigned = isSigned
        }
    }

    public static func parse(_ data: Data) throws -> [Item] {
        let document = try XMLDocument(data: data)
        return try document.nodes(forXPath: "//item").map { item in
            func text(_ name: String) throws -> String {
                try item.nodes(forXPath: "*[name()='sparkle:\(name)']").first?.stringValue ?? ""
            }
            let signature = try item.nodes(forXPath: "enclosure/@*[name()='sparkle:edSignature']").first
            return Item(version: try text("shortVersionString"), build: try text("version"),
                        isBeta: try text("channel") == "beta",
                        isSigned: signature?.stringValue?.isEmpty == false)
        }
    }

    public static func run() async -> Int32 {
        func check(_ label: String, _ passed: Bool) {
            print("  \(passed ? "\u{001B}[32m✓\u{001B}[0m" : "\u{001B}[31m✗\u{001B}[0m") \(label)")
        }

        let info = Bundle.main.infoDictionary ?? [:]
        print("\n\u{001B}[1mSnapper update check\u{001B}[0m")
        print("  installed:  \(AppInfo.version) (build \(AppInfo.build))")
        guard AppUpdater.isConfigured(info),
              let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)) else {
            check("this build has an update feed", false)
            return 1
        }
        print("  feed:       \(feed.absoluteString)\n")

        do {
            let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            check("the feed answered (HTTP \(status))", status == 200)
            guard status == 200 else { return 1 }

            let items = try parse(data)
            check("\(items.count) release(s) in the feed", !items.isEmpty)
            guard !items.isEmpty else { return 1 }
            for item in items {
                let newer = item.build.compare(AppInfo.build, options: .numeric) == .orderedDescending
                print("    \(item.version) (build \(item.build))\(item.isBeta ? ", beta" : "")\(newer ? ", newer than this copy" : "")")
            }
            let allSigned = items.allSatisfy(\.isSigned)
            check("every release is signed", allSigned)
            return allSigned ? 0 : 1
        } catch {
            check("reading the feed — \(error.localizedDescription)", false)
            return 1
        }
    }
}
