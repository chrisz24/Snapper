import Foundation
import AppKit
import CryptoKit
import Security

/// Downloads an update and hands it to macOS's own Installer.
///
/// The important part of this file is not the download — it is everything between the download
/// finishing and the package being opened. A downloaded installer is arbitrary code that will run
/// with administrator rights, so it is checked three ways first:
///
///   1. `pkgutil` reports it signed with a Developer ID Installer certificate **that Apple issued**.
///      A certificate merely *named* "Developer ID Installer" is something anyone can make, so the
///      name alone counts for nothing.
///   2. That certificate belongs to **the same team that signed the running copy of Snapper**, read
///      from our own signature rather than hard-coded, so a fork checks against its own team. A copy
///      with no team of its own — ad-hoc or self-signed — has nothing to compare against, so it does
///      not install in place at all and sends the user to the release page instead.
///   3. Gatekeeper accepts it *as notarized*, for that same team. An `accepted` from a Mac with
///      Gatekeeper switched off proves nothing, so the verdict's source has to say so.
///
/// Failing any of those, the download is deleted, folder and all, and nothing is opened. Skipping
/// these and simply opening whatever arrived would make the updater a way to run code on the user's
/// machine for anyone who could interfere with the download.
///
/// A verified package then waits while the user reads the confirmation, for as long as they like.
/// It sits in a folder only this user can enter, but anything running as this user could still
/// replace it — so `recheck` compares it against the hash taken at verification and runs every
/// check again immediately before it is opened.
@MainActor
public final class UpdateInstaller: ObservableObject {

    public enum Progress: Equatable, Sendable {
        case downloading(fraction: Double, received: Int64, expected: Int64)
        case verifying
    }

    public enum Failure: LocalizedError, Equatable, Sendable {
        case notInstallable
        /// The running copy has no Developer ID team, so there is nothing to pin the download to.
        case unverifiableSigner
        case transfer(String)
        case unsigned
        case wrongTeam(found: String, expected: String)
        case notNotarized(String)
        /// The file on disk is no longer the one that was verified.
        case changedSinceVerification
        case couldNotOpen
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .notInstallable:
                "That release has no installer package attached."
            case .unverifiableSigner:
                "This copy of \(AppInfo.name) is not signed with a Developer ID, so it cannot check "
                    + "who signed the update."
            case .transfer(let detail):
                "The download did not finish — \(detail)"
            case .unsigned:
                "The downloaded installer is not signed with a Developer ID. It was discarded."
            case .wrongTeam(let found, let expected):
                "The downloaded installer is signed by team \(found), not \(expected). It was discarded."
            case .notNotarized(let detail):
                "macOS would not accept the downloaded installer — \(detail). It was discarded."
            case .changedSinceVerification:
                "The downloaded installer changed after it was checked. It was discarded."
            case .couldNotOpen:
                "macOS could not open the downloaded installer."
            case .cancelled:
                "Cancelled."
            }
        }
    }

    /// A package that passed every check, and what it looked like when it did.
    public struct VerifiedPackage: Equatable, Sendable {
        public let url: URL
        /// The team that signed it, which is always the running copy's own.
        public let team: String
        /// Hex SHA-256 of the file as it was verified.
        public let sha256: String

        public init(url: URL, team: String, sha256: String) {
            self.url = url
            self.team = team
            self.sha256 = sha256
        }

        /// The private folder the package was downloaded into. It goes when the package does.
        public var folder: URL { url.deletingLastPathComponent() }
    }

    /// How "Install" is offered for a release on this copy.
    public enum Offer: Equatable, Sendable {
        /// Download, verify against this copy's team, and hand to Installer.
        case inPlace
        /// Open this in the browser instead.
        case browser(URL)
    }

    @Published public private(set) var progress: Progress?

    /// Set by `cancel()` and never cleared until the next `fetch`. Checked once the work has
    /// unwound, so a Cancel that lands after the last step finished still wins.
    public private(set) var isCancelled = false

    private var work: Task<Result<VerifiedPackage, Failure>, Never>?
    private let session: URLSession
    private let runningTeam: String?
    private let downloads: URL

    /// Everything here is injectable so the suite can drive the no-team and cancel paths without
    /// a network or the real temporary folder. In the app, the team is always read from our own
    /// signature and downloads go to the per-user temporary folder.
    public init(session: URLSession = UpdateInstaller.makeDownloadSession(),
                runningTeam: String? = UpdateInstaller.runningTeamIdentifier,
                downloadsIn downloads: URL = FileManager.default.temporaryDirectory) {
        self.session = session
        self.runningTeam = runningTeam
        self.downloads = downloads
    }

    public var isWorking: Bool { progress != nil }

    /// The download's own session. The update check's caps a whole request at 30 seconds, which is
    /// right for a few kilobytes of JSON and would fail any real installer on a slow connection.
    /// Here only a *stalled* transfer gives up quickly; the download as a whole gets half an hour.
    public nonisolated static func makeDownloadSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 30 * 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    /// Whether a release can be installed in place by this copy, or has to go to the browser.
    ///
    /// Pure, so the suite can check the case that matters most: a copy with no team of its own
    /// must not install anything in place. "Signed by the same developer as this copy" would then
    /// mean "signed by anyone Apple has notarized", which is no check at all.
    public nonisolated static func offer(for release: GitHubRelease, runningTeam: String?) -> Offer {
        guard release.installerPackage != nil else { return .browser(release.downloadURL) }
        guard runningTeam != nil else { return .browser(release.pageURL) }
        return .inPlace
    }

    /// Downloads and verifies. Returns the package, ready to open once `recheck` has passed it.
    public func fetch(_ release: GitHubRelease) async -> Result<VerifiedPackage, Failure> {
        guard let asset = release.installerPackage else { return .failure(.notInstallable) }
        // Fail closed, before anything touches the network. Without a team of our own there is
        // nothing to pin the package to.
        guard let expectedTeam = runningTeam else { return .failure(.unverifiableSigner) }
        guard work == nil else { return .failure(.transfer("another download is already running")) }

        // Folders left by an install that crashed, was abandoned, or was handed to `sudo installer`.
        Self.sweepStaleDownloads(in: downloads)

        isCancelled = false
        progress = .downloading(fraction: 0, received: 0, expected: Int64(asset.byteCount))
        defer { progress = nil }

        // A task of its own so that `cancel()` has something to cancel. Cancelling it cancels the
        // URLSession transfer, and terminates pkgutil or spctl if one is running.
        let work = Task { await self.downloadAndVerify(asset, expectedTeam: expectedTeam) }
        self.work = work
        let outcome = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        self.work = nil

        if case .success(let package) = outcome, isCancelled || Task.isCancelled {
            Self.discard(package)
            return .failure(.cancelled)
        }
        return outcome
    }

    public func cancel() {
        isCancelled = true
        work?.cancel()
        progress = nil
    }

    private func downloadAndVerify(_ asset: GitHubRelease.Asset,
                                   expectedTeam: String) async -> Result<VerifiedPackage, Failure> {
        let downloaded: URL
        do {
            downloaded = try await download(asset)
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { return .failure(.cancelled) }
            return .failure(error as? Failure ?? .transfer(error.localizedDescription))
        }
        guard !Task.isCancelled else {
            Self.discard(downloaded)
            return .failure(.cancelled)
        }

        progress = .verifying
        do {
            return .success(try await Self.verify(downloaded, expectedTeam: expectedTeam))
        } catch {
            // Anything that fails verification is deleted rather than left in a temporary folder
            // where it could still be opened by hand.
            Self.discard(downloaded)
            if Task.isCancelled || Self.isCancellation(error) { return .failure(.cancelled) }
            return .failure(error as? Failure ?? .notNotarized(error.localizedDescription))
        }
    }

    /// URLSession reports a cancelled transfer as `URLError(.cancelled)`, not `CancellationError`.
    /// Both mean the user pressed Cancel, and neither is worth an error alert.
    public nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let failure = error as? Failure { return failure == .cancelled }
        return (error as? URLError)?.code == .cancelled
    }

    // MARK: - Download

    private func download(_ asset: GitHubRelease.Asset) async throws -> URL {
        let reporter = ProgressReporter { [weak self] fraction, received, expected in
            Task { @MainActor in
                guard let self, self.progress != nil else { return }
                self.progress = .downloading(fraction: fraction, received: received, expected: expected)
            }
        }

        // GitHub redirects release downloads to a storage host; the default redirect handling is
        // what follows it.
        let (temporary, response) = try await session.download(from: asset.url, delegate: reporter)

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure.transfer("GitHub replied with HTTP \(http.statusCode)")
        }

        // URLSession's temporary file has no extension, and both `pkgutil` and Installer decide what
        // a file is from its name. It also has to leave the location URLSession will clean up.
        let directory: URL
        do {
            directory = try Self.makePrivateFolder(in: downloads)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        let destination = directory.appendingPathComponent(Self.localFileName(for: asset.name))
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return destination
    }

    /// Every download gets a folder named with this and a UUID, which is also how leftovers are
    /// recognised later.
    public nonisolated static let folderPrefix = "Snapper-Update-"

    /// A new folder that only this user can enter, under a name nobody could have guessed in
    /// advance. Created exclusively: a folder already at that path is an error, not something to
    /// reuse.
    public nonisolated static func makePrivateFolder(
        in parent: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let directory = parent.appendingPathComponent("\(folderPrefix)\(UUID().uuidString)",
                                                      isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        // Applied again explicitly, so the result does not depend on the umask.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return directory
    }

    /// The name a download is saved under: the asset's name cut down to letters, digits, dot, dash
    /// and underscore, and always ending in `.pkg`, which is what pkgutil and Installer go by.
    ///
    /// The name comes from the release feed, so it is not trusted to be one harmless path
    /// component. A slash would put the file outside its private folder, and a newline would let
    /// the name write lines of its own into the pkgutil and spctl output that the checks read.
    public nonisolated static func localFileName(for assetName: String) -> String {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        var name = String(String.UnicodeScalarView(assetName.unicodeScalars.filter(allowed.contains)))
        while name.hasPrefix(".") { name.removeFirst() }
        if !name.lowercased().hasSuffix(".pkg") { name += ".pkg" }
        return name == ".pkg" ? "\(AppInfo.name)-Update.pkg" : name
    }

    /// Deletes a downloaded package along with its private folder. The folder only goes when it is
    /// recognisably one of ours, so a package anywhere else never takes its parent with it.
    public nonisolated static func discard(_ package: URL) {
        let folder = package.deletingLastPathComponent()
        if folder.lastPathComponent.hasPrefix(folderPrefix) {
            removeDownloadFolder(folder)
        } else {
            try? FileManager.default.removeItem(at: package)
        }
    }

    public nonisolated static func discard(_ package: VerifiedPackage) {
        discard(package.url)
    }

    /// Deletes one of our download folders and whatever is in it. A folder without our prefix is
    /// left alone, whoever asks.
    public nonisolated static func removeDownloadFolder(_ folder: URL) {
        guard folder.lastPathComponent.hasPrefix(folderPrefix) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// How long a downloaded package is kept before a later run clears it away. Long enough for a
    /// `--download-only` caller to get round to `sudo installer`; short enough that abandoned
    /// downloads do not pile up.
    public nonisolated static let staleDownloadAge: TimeInterval = 24 * 60 * 60

    /// Removes download folders left behind by earlier runs. Only folders carrying our prefix, only
    /// real directories rather than symlinks, and only once they are older than `age` — a younger
    /// one may belong to an Installer that is still running. Returns how many were removed.
    @discardableResult
    public nonisolated static func sweepStaleDownloads(
        in parent: URL = FileManager.default.temporaryDirectory,
        olderThan age: TimeInterval = staleDownloadAge,
        now: Date = Date()
    ) -> Int {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: keys) else { return 0 }

        var removed = 0
        for entry in entries where entry.lastPathComponent.hasPrefix(folderPrefix) {
            guard let values = try? entry.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) >= age
            else { continue }
            if (try? FileManager.default.removeItem(at: entry)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: - Verification

    /// The team that signed the running app, read from its own signature. Nil for an unsigned or
    /// ad-hoc build, which is the case when running straight out of `swift build`, and for the
    /// self-signed `make cert` identity, whose certificate carries no team.
    public nonisolated static var runningTeamIdentifier: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }

        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &information) == errSecSuccess,
              let dictionary = information as? [String: Any] else { return nil }

        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Runs every check against a downloaded package and returns it with its team and hash.
    ///
    /// The file is hashed before the tools run and again after, so the hash recorded is of exactly
    /// what was checked: a file swapped part-way through fails here rather than slipping past.
    nonisolated static func verify(_ package: URL, expectedTeam: String) async throws -> VerifiedPackage {
        let before = try sha256(of: package)

        let signature = try await run(pkgutil, ["--check-signature", package.path])
        guard let team = signingTeam(pkgutilStatus: signature.status, output: signature.output) else {
            throw Failure.unsigned
        }

        // Pinning to our own team is what makes this meaningful. Accepting any Developer ID would
        // accept a package signed by anyone with an Apple developer account.
        guard team == expectedTeam else {
            throw Failure.wrongTeam(found: team, expected: expectedTeam)
        }

        // Gatekeeper's own assessment, which is what proves Apple notarized it.
        let assessment = try await run(spctl, ["--assess", "--type", "install", "-vv", package.path])
        if let refusal = gatekeeperRefusal(spctlStatus: assessment.status, output: assessment.output,
                                           expectedTeam: expectedTeam) {
            throw refusal
        }

        guard try sha256(of: package) == before else { throw Failure.changedSinceVerification }
        return VerifiedPackage(url: package, team: team, sha256: before)
    }

    /// Checks a verified package again, immediately before it is opened. Returns nil when it is
    /// still the same file and still passes; otherwise discards it and says why.
    ///
    /// The comparison against the recorded hash comes first and is cheap; the full verification
    /// then runs again, because what matters is what is on disk at the moment Installer is given
    /// it, not what was there when the alert went up.
    public nonisolated static func recheck(_ package: VerifiedPackage) async -> Failure? {
        do {
            guard isUnchanged(package) else { throw Failure.changedSinceVerification }
            let again = try await verify(package.url, expectedTeam: package.team)
            guard again.sha256 == package.sha256 else { throw Failure.changedSinceVerification }
            try Task.checkCancellation()
            return nil
        } catch {
            discard(package)
            if Task.isCancelled || isCancellation(error) { return .cancelled }
            return error as? Failure ?? .notNotarized(error.localizedDescription)
        }
    }

    /// Whether the package on disk is still a plain file with the hash taken at verification.
    public nonisolated static func isUnchanged(_ package: VerifiedPackage) -> Bool {
        (try? sha256(of: package.url)) == package.sha256
    }

    /// Hex SHA-256 of a file. Refuses anything but a regular file: opened with `O_NOFOLLOW`, so a
    /// symlink put in the package's place is an error rather than a way to hash something else.
    public nonisolated static func sha256(of file: URL) throws -> String {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var information = stat()
        guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == S_IFREG else {
            throw Failure.changedSinceVerification
        }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What pkgutil says about a package signed with a Developer ID certificate that chains to
    /// Apple. Anything else — "signed by untrusted certificate" for one somebody made themselves,
    /// "no signature", an Apple or App Store signature — is not something this updater installs.
    public nonisolated static let trustedPkgutilStatus =
        "Status: signed by a developer certificate issued by Apple for distribution"

    /// The team that signed a package, provided pkgutil vouches for the signature. Nil otherwise.
    ///
    /// All three are required: pkgutil exited 0; its `Status:` line says the certificate was issued
    /// by Apple for distribution, rather than merely bearing the right name; and the leaf of the
    /// chain is a Developer ID Installer certificate with a team in it.
    ///
    /// Pure string work with no actor requirement, and public so the suite can exercise it against
    /// real `pkgutil` output — this is the check that decides whether downloaded code gets run.
    public nonisolated static func signingTeam(pkgutilStatus: Int32, output: String) -> String? {
        guard pkgutilStatus == 0 else { return nil }
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // The header above it is `Package "<file name>":`, which never starts with "Status:", so
        // the name cannot stand in for this line.
        guard let status = lines.first(where: { $0.hasPrefix("Status:") }),
              status == trustedPkgutilStatus
        else { return nil }
        return teamIdentifier(inPkgutilOutput: output)
    }

    /// Pulls the team out of the chain's first entry, `1. Developer ID Installer: Some Name (TEAMID)`.
    ///
    /// Only that entry is read. The intermediate and root are Apple's and carry no team, and the
    /// `Package "<name>":` header repeats the file's name, which could say anything at all. This
    /// only reads the leaf; `signingTeam` is what decides whether it can be believed.
    public nonisolated static func teamIdentifier(inPkgutilOutput output: String) -> String? {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let chain = lines.firstIndex(of: "Certificate Chain:"),
              lines.indices.contains(chain + 1)
        else { return nil }
        let leaf = lines[chain + 1]
        guard leaf.hasPrefix("1. Developer ID Installer: ") else { return nil }
        return trailingTeam(in: leaf)
    }

    /// The `TEAMID` at the end of `… (TEAMID)`. Apple's team identifiers are ten upper-case letters
    /// and digits; anything else in that position is not one.
    nonisolated static func trailingTeam(in line: String) -> String? {
        guard line.hasSuffix(")"), let open = line.lastIndex(of: "(") else { return nil }
        let team = line[line.index(after: open)..<line.index(before: line.endIndex)]
        guard team.count == 10,
              team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) })
        else { return nil }
        return String(team)
    }

    /// Why Gatekeeper's assessment does not show the package was notarized for `expectedTeam`, or
    /// nil when it does.
    ///
    /// `accepted` alone is not enough. With Gatekeeper assessments switched off, spctl accepts
    /// everything and says `override=security disabled`; and a package can be accepted for reasons
    /// that have nothing to do with notarization. What counts is a `source=Notarized Developer ID`
    /// verdict whose `origin=` names the same team pkgutil reported.
    ///
    /// Pure, so the suite can feed it each of those outputs.
    public nonisolated static func gatekeeperRefusal(spctlStatus: Int32, output: String,
                                                     expectedTeam: String) -> Failure? {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ key: String) -> String? {
            lines.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
        }

        if value("override") != nil {
            return .notNotarized("Gatekeeper is turned off on this Mac, so it cannot confirm "
                                 + "Apple notarized it")
        }
        guard spctlStatus == 0, lines.contains(where: { $0.hasSuffix(": accepted") }) else {
            let reason = value("source").map { "Gatekeeper rejected it (\($0))" }
                ?? lines.last(where: { !$0.isEmpty })
                ?? "Gatekeeper rejected it"
            return .notNotarized(reason)
        }
        guard let source = value("source"), source == "Notarized Developer ID" else {
            let found = value("source") ?? "no stated source"
            return .notNotarized("Gatekeeper accepted it as \(found), not as notarized")
        }
        guard let origin = value("origin"), origin.hasPrefix("Developer ID Installer: "),
              let team = trailingTeam(in: origin)
        else {
            return .notNotarized("Gatekeeper did not say who signed it")
        }
        guard team == expectedTeam else {
            return .wrongTeam(found: team, expected: expectedTeam)
        }
        return nil
    }

    // MARK: - Running the tools

    private nonisolated static let pkgutil = "/usr/sbin/pkgutil"
    private nonisolated static let spctl = "/usr/sbin/spctl"

    /// How long pkgutil or spctl may take. spctl can look the notarization ticket up online, which
    /// is usually quick and occasionally is not; past this, the check counts as failed rather than
    /// leaving the update hanging.
    nonisolated static let toolTimeout: TimeInterval = 60

    struct ToolOutput: Sendable {
        let status: Int32
        let output: String
    }

    /// Runs a tool on a background queue — a slow spctl run on the main actor used to freeze the
    /// menu bar — with a time limit, terminating it if the surrounding task is cancelled.
    nonisolated static func run(_ launchPath: String, _ arguments: [String],
                                timeout: TimeInterval = toolTimeout) async throws -> ToolOutput {
        let tool = RunningTool(launchPath: launchPath, arguments: arguments)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result(catching: { try tool.runToCompletion(timeout: timeout) }))
                }
            }
        } onCancel: {
            tool.stop()
        }
    }
}

/// One pkgutil or spctl run. It blocks a background queue while it runs, and can be stopped from
/// anywhere: by cancellation, or by its own deadline.
private final class RunningTool: @unchecked Sendable {
    private let process = Process()
    private let pipe = Pipe()
    private let lock = NSLock()
    private var launched = false
    private var stopped = false
    private var timedOut = false

    init(launchPath: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
    }

    func runToCompletion(timeout: TimeInterval) throws -> UpdateInstaller.ToolOutput {
        try lock.withLock {
            // Cancelled before it started, so there is nothing to wait for.
            if stopped { throw CancellationError() }
            try process.run()
            launched = true
        }

        let deadline = DispatchWorkItem { [self] in stop(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        // Read before waiting: a full pipe buffer would otherwise deadlock the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()

        let (wasStopped, didTimeOut) = lock.withLock { (stopped, timedOut) }
        if didTimeOut {
            let name = process.executableURL?.lastPathComponent ?? "the check"
            throw UpdateInstaller.Failure.notNotarized("\(name) did not finish within \(Int(timeout)) seconds")
        }
        if wasStopped { throw CancellationError() }
        return UpdateInstaller.ToolOutput(status: process.terminationStatus,
                                          output: String(decoding: data, as: UTF8.self))
    }

    func stop(timedOut: Bool = false) {
        let signalled: Bool = lock.withLock {
            // A cancel counts even before launch; a deadline only matters for a tool still running.
            if !timedOut { stopped = true }
            guard launched, process.isRunning else { return false }
            if timedOut {
                self.timedOut = true
                stopped = true
            }
            process.terminate()
            return true
        }
        guard signalled else { return }
        // SIGTERM is a request. Anything still there shortly afterwards gets SIGKILL, so the read in
        // `runToCompletion` cannot be left waiting on it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.withLock {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

/// Bridges `URLSessionDownloadDelegate` progress onto a closure.
private final class ProgressReporter: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void

    init(onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        // A server that sends no Content-Length reports -1; showing a fraction from that would draw
        // a bar that runs backwards.
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        onProgress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
    }

    /// Required by the protocol; the async `download(from:delegate:)` returns the file itself.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}
