import AppKit
import Combine
import Sparkle

/// In-app updates through Sparkle 2.
///
/// The feed (`SUFeedURL`) and the EdDSA public key (`SUPublicEDKey`) come from Info.plist. The feed
/// is published by updates.chrisziko.net, which mirrors this repository's GitHub releases. Sparkle
/// checks once a day, verifies both the EdDSA signature and that the update is signed by the same
/// developer as the running copy, then installs and relaunches.
@MainActor
public final class AppUpdater: NSObject, ObservableObject {
    public static let shared = AppUpdater()

    @Published public private(set) var canCheck = false
    @Published public private(set) var lastChecked: Date?
    @Published public var automaticChecks = false {
        didSet {
            guard let updater, updater.automaticallyChecksForUpdates != automaticChecks else { return }
            updater.automaticallyChecksForUpdates = automaticChecks
        }
    }
    @Published public var automaticInstalls = false {
        didSet {
            guard let updater, updater.automaticallyDownloadsUpdates != automaticInstalls else { return }
            updater.automaticallyDownloadsUpdates = automaticInstalls
        }
    }

    private var controller: SPUStandardUpdaterController?
    private var updater: SPUUpdater? { controller?.updater }
    private var started = false
    /// Set by `stop()`; Sparkle has no way to stop an updater, so checks are refused instead.
    private var stopped = false

    /// Built without starting, so the settings pane can show the switches in a diagnostic mode that
    /// must not check for, or offer, anything.
    private override init() {
        super.init()
        guard Self.isConfigured(Bundle.main.infoDictionary ?? [:]) else { return }
        LegacyUpdateSettings.migrate(.standard)
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        automaticInstalls = controller.updater.automaticallyDownloadsUpdates
        lastChecked = controller.updater.lastUpdateCheckDate
    }

    /// False for a build with no feed or key — a fork, or a binary run outside an app bundle.
    public var isAvailable: Bool { controller != nil }

    /// A build updates itself only when Info.plist names an https feed and a public key.
    public nonisolated static func isConfigured(_ info: [String: Any]) -> Bool {
        guard let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)), feed.scheme == "https",
              let key = info["SUPublicEDKey"] as? String, !key.isEmpty else { return false }
        return true
    }

    /// Starts the daily checks. Not called in the command-line modes.
    public func start() {
        guard let updater, !started else { return }
        do {
            try updater.start()
        } catch {
            NSLog("%@: the updater did not start: %@", AppInfo.name, error.localizedDescription)
            return
        }
        started = true
        updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
        updater.publisher(for: \.lastUpdateCheckDate).receive(on: RunLoop.main).assign(to: &$lastChecked)
    }

    /// Nothing may be fetched, or written back, once the uninstaller has run.
    public func stop() { stopped = true }

    /// "Check for Updates…". Sparkle shows its own progress, release notes and install windows, and
    /// answers whatever the outcome.
    public func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    /// Pre-releases are published on the feed's `beta` channel.
    public func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        SettingsStore.shared.includePrereleaseUpdates ? ["beta"] : []
    }

    public func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if stopped { throw CocoaError(.userCancelled) }
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    /// A menu bar app has no Dock icon to badge, so a scheduled update is shown without taking the
    /// keyboard away from whatever is being typed into.
    public nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}

/// What the GitHub-based updater (0.1.x) stored, carried over once.
public enum LegacyUpdateSettings {
    public static let automaticChecks = "automaticUpdateChecks"
    public static let retired = ["lastUpdateCheck", "skippedUpdateVersion"]
    /// Sparkle's own key.
    public static let sparkleAutomaticChecks = "SUEnableAutomaticChecks"

    /// Someone who turned automatic checks off keeps them off; the rest of the old state goes.
    public static func migrate(_ defaults: UserDefaults) {
        if let enabled = defaults.object(forKey: automaticChecks) as? Bool {
            if !enabled { defaults.set(false, forKey: sparkleAutomaticChecks) }
            defaults.removeObject(forKey: automaticChecks)
        }
        retired.forEach(defaults.removeObject(forKey:))
    }
}
