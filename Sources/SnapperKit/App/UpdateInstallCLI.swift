import AppKit

/// `--install-update`: check, download, verify, and install, from a terminal or a script.
///
///     Snapper.app/Contents/MacOS/Snapper --install-update
///     Snapper.app/Contents/MacOS/Snapper --install-update --download-only
///
/// The verification is the same as the in-app updater's, and for the same reason: the package is
/// about to run with administrator rights, so it must be signed by the team that signed this copy
/// and notarized for it, or it is deleted unopened. A copy with no team of its own — ad-hoc or
/// self-signed — refuses outright and points at the release page.
///
/// Installing needs administrator rights, which this deliberately does not try to acquire. Running
/// the app as root would write root-owned files into the user's preferences and support folders and
/// quietly break the ordinary copy. Instead the verified package is handed to macOS's Installer,
/// which asks for the password itself — and `--download-only` prints a `sudo installer` command, so
/// an unattended caller never has to start a GUI at all.
public enum UpdateInstallCLI {

    public static func run(settings: SettingsStore, downloadOnly: Bool) async -> Int32 {
        func mark(_ ok: Bool) -> String {
            ok ? "\u{001B}[32m✓\u{001B}[0m" : "\u{001B}[31m✗\u{001B}[0m"
        }

        print("\n\u{001B}[1m\(AppInfo.name) update install\u{001B}[0m")
        print("  installed:  \(AppInfo.version) (build \(AppInfo.build))")
        if AppInfo.currentVersion == nil {
            print("  \u{001B}[33mnote\u{001B}[0m: this binary is not in an app bundle, so it is treated as"
                  + " 0.0.0 and every release looks newer. Run the one inside Snapper.app.")
        }
        print("")

        let checker = await UpdateChecker(settings: settings)
        let outcome = await checker.check()

        let release: GitHubRelease
        switch outcome {
        case .upToDate:
            let current = await checker.currentVersion.displayString
            print("  \(mark(true)) nothing newer than \(current)")
            print("\n\u{001B}[32mup to date\u{001B}[0m\n")
            return 0
        case .failed(let error):
            print("  \(mark(false)) could not check — \(error.localizedDescription)")
            print("")
            return 1
        case .updateAvailable(let found):
            release = found
            print("  \(mark(true)) \(found.version.displayString) is available")
        }

        guard let asset = release.installerPackage else {
            print("  \(mark(false)) that release has no installer package attached")
            print("      \(release.pageURL.absoluteString)")
            print("")
            return 1
        }

        // Fail closed, exactly as the in-app updater does: with no team of our own there is nothing
        // to pin the package to, and "notarized by Apple" alone admits any developer's package.
        guard UpdateInstaller.offer(for: release, runningTeam: UpdateInstaller.runningTeamIdentifier)
                == .inPlace else {
            print("  \(mark(false)) this copy is not signed with a Developer ID, so it cannot check who")
            print("      signed the update and will not install it. Download it from the release page:")
            print("      \(release.pageURL.absoluteString)")
            print("")
            return 1
        }

        let megabytes = String(format: "%.1f", Double(asset.byteCount) / 1_048_576)
        print("  … downloading \(asset.name) (\(megabytes) MB)")

        let installer = await UpdateInstaller()
        switch await installer.fetch(release) {
        case .failure(let failure):
            print("  \(mark(false)) \(failure.errorDescription ?? "failed")")
            print("")
            return 1

        case .success(let package):
            print("  \(mark(true)) signed by team \(package.team), the same team as this copy, and notarized")
            print("")
            print("  package: \(package.url.path)")
            print("  sha256:  \(package.sha256)")
            print("")

            if downloadOnly {
                // Not `sudo installer -pkg <path>`: the package sits in a folder this user can write
                // to until someone runs the command, which could be much later. This copies it
                // somewhere only root can touch first, and installs only if that copy is still the
                // file that was verified.
                print("  Install it with:")
                print("    \(installCommand(for: package))")
                print("")
                return 0
            }

            // Checked again right before it is opened, as the in-app updater does after its
            // confirmation alert.
            if let failure = await UpdateInstaller.recheck(package) {
                print("  \(mark(false)) \(failure.errorDescription ?? "failed")")
                print("")
                return 1
            }
            guard await MainActor.run(body: { NSWorkspace.shared.open(package.url) }) else {
                UpdateInstaller.discard(package)
                print("  \(mark(false)) \(UpdateInstaller.Failure.couldNotOpen.errorDescription ?? "failed")")
                print("")
                return 1
            }
            print("  Handed to macOS Installer, which will ask for your password.")
            print("  To install without a prompt instead, re-run with --download-only and use")
            print("  the sudo command it prints.")
            print("")
            return 0
        }
    }

    /// The command `--download-only` prints: copy the package into a fresh folder owned by root,
    /// confirm the copy's SHA-256 is the one recorded at verification, and only then install it.
    /// Once the copy is in root's folder nothing running as the user can change it, so the hash
    /// check cannot be raced, however long after the download the command is run.
    ///
    /// The path and hash go in as positional arguments rather than spliced into the script, so the
    /// script itself is a constant. Public so the suite can check the quoting.
    public static func installCommand(for package: UpdateInstaller.VerifiedPackage) -> String {
        let script = #"d=$(mktemp -d) || exit 1; cp "$0" "$d/update.pkg" && "#
            + #"if [ "$(shasum -a 256 < "$d/update.pkg" | cut -c1-64)" = "$1" ]; "#
            + #"then installer -pkg "$d/update.pkg" -target /; "#
            + #"else echo "the package changed since it was checked; not installing" >&2; false; fi; "#
            + #"s=$?; rm -rf "$d"; exit $s"#
        return "sudo /bin/sh -c \(shellQuoted(script)) \(shellQuoted(package.url.path)) \(shellQuoted(package.sha256))"
    }

    /// Single-quoted for a POSIX shell, with any single quote inside closed, escaped and reopened.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
