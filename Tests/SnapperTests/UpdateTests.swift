import Foundation
import SnapperKit

enum UpdateTests {

    static func run() {
        Harness.suite("Update configuration") {
            let good = ["SUFeedURL": "https://updates.example.com/appcast.xml", "SUPublicEDKey": "abc="]

            Harness.test("an https feed and a key are both required") {
                Harness.expect(AppUpdater.isConfigured(good))
                Harness.expect(!AppUpdater.isConfigured([:]))
                Harness.expect(!AppUpdater.isConfigured(good.merging(["SUFeedURL": "http://updates.example.com/x"]) { $1 }))
                Harness.expect(!AppUpdater.isConfigured(good.merging(["SUPublicEDKey": ""]) { $1 }))
            }

            Harness.test("the Info.plist that ships is configured, and sends no system profile") {
                let root = URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let data = try Data(contentsOf: root.appending(path: "Resources/Info.plist.in"))
                let info = try Harness.require(
                    PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                    "the Info.plist template")
                Harness.expect(AppUpdater.isConfigured(info))
                Harness.expectEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
                Harness.expect(info["SUEnableSystemProfiling"] == nil)
                // EdDSA public keys are 32 bytes; a mangled one would strand every copy that ships with it.
                let key = (info["SUPublicEDKey"] as? String).flatMap { Data(base64Encoded: $0) }
                Harness.expectEqual(key?.count, 32)
            }
        }

        Harness.suite("Settings from the old updater") {
            Harness.test("automatic checks switched off stay off, and the old state goes") {
                try withDefaults { defaults in
                    defaults.set(false, forKey: LegacyUpdateSettings.automaticChecks)
                    defaults.set(123.0, forKey: "lastUpdateCheck")
                    defaults.set("0.1.7", forKey: "skippedUpdateVersion")
                    LegacyUpdateSettings.migrate(defaults)
                    Harness.expectEqual(defaults.object(forKey: LegacyUpdateSettings.sparkleAutomaticChecks) as? Bool, false)
                    for key in LegacyUpdateSettings.retired + [LegacyUpdateSettings.automaticChecks] {
                        Harness.expect(defaults.object(forKey: key) == nil, key)
                    }
                }
            }

            Harness.test("left on, or never touched, Sparkle's default applies") {
                for old in [true, nil] as [Bool?] {
                    try withDefaults { defaults in
                        if let old { defaults.set(old, forKey: LegacyUpdateSettings.automaticChecks) }
                        LegacyUpdateSettings.migrate(defaults)
                        Harness.expect(defaults.object(forKey: LegacyUpdateSettings.sparkleAutomaticChecks) == nil)
                    }
                }
            }

            Harness.test("migrating again does not undo a later choice") {
                try withDefaults { defaults in
                    defaults.set(false, forKey: LegacyUpdateSettings.automaticChecks)
                    LegacyUpdateSettings.migrate(defaults)
                    defaults.set(true, forKey: LegacyUpdateSettings.sparkleAutomaticChecks)
                    LegacyUpdateSettings.migrate(defaults)
                    Harness.expect(defaults.bool(forKey: LegacyUpdateSettings.sparkleAutomaticChecks))
                }
            }

            Harness.test("the pre-release choice keeps its key, and is off by default") {
                try withDefaults { defaults in
                    MainActor.assumeIsolated {
                        Harness.expect(!SettingsStore(defaults: defaults).includePrereleaseUpdates)
                        defaults.set(true, forKey: "includePrereleaseUpdates")
                        LegacyUpdateSettings.migrate(defaults)
                        Harness.expect(SettingsStore(defaults: defaults).includePrereleaseUpdates)
                    }
                }
            }
        }

        Harness.suite("Reading the feed (--update-check)") {
            Harness.test("reads version, build, channel and signature") {
                let feed = """
                <?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
                <item><sparkle:version>202612021200</sparkle:version><sparkle:shortVersionString>0.2.0</sparkle:shortVersionString>
                <enclosure url="https://example.com/a.zip" sparkle:edSignature="sig=" length="1"/></item>
                <item><sparkle:version>202612031200</sparkle:version><sparkle:shortVersionString>0.3.0-beta.1</sparkle:shortVersionString>
                <sparkle:channel>beta</sparkle:channel><enclosure url="https://example.com/b.zip" length="1"/></item>
                </channel></rss>
                """
                Harness.expectEqual(try UpdateSelfTest.parse(Data(feed.utf8)), [
                    .init(version: "0.2.0", build: "202612021200", isBeta: false, isSigned: true),
                    .init(version: "0.3.0-beta.1", build: "202612031200", isBeta: true, isSigned: false),
                ])
            }
        }
    }

    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "snapper.tests.updates.\(UUID().uuidString)"
        let defaults = try Harness.require(UserDefaults(suiteName: suite), "a defaults suite")
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
