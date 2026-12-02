import Foundation
import SnapperKit

enum UpdateTests {

    /// A trimmed-down copy of what `GET /repos/:owner/:repo/releases` actually returns, including
    /// the parts that have to be ignored: a draft, an unparseable tag, a checksum asset, and a
    /// release created most recently but numbered lowest.
    private static let feed = """
    [
      {
        "tag_name": "v0.9.0",
        "name": "Snapper 0.9.0",
        "body": "Newest by date, lowest by number.",
        "html_url": "https://github.com/chrisz24/Snapper/releases/tag/v0.9.0",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-08-20T10:00:00Z",
        "assets": [
          { "name": "Snapper-0.9.0.dmg", "browser_download_url": "https://example.invalid/0.9.0.dmg", "size": 5242880, "state": "uploaded" }
        ]
      },
      {
        "tag_name": "v1.2.0",
        "name": "Snapper 1.2.0",
        "body": "Real latest.",
        "html_url": "https://github.com/chrisz24/Snapper/releases/tag/v1.2.0",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-08-01T10:00:00Z",
        "assets": [
          { "name": "Snapper-1.2.0-checksums.txt", "browser_download_url": "https://example.invalid/sum", "size": 96, "state": "uploaded" },
          { "name": "Snapper-1.2.0.zip", "browser_download_url": "https://example.invalid/1.2.0.zip", "size": 4194304, "state": "uploaded" },
          { "name": "Snapper-1.2.0.dmg", "browser_download_url": "https://example.invalid/1.2.0.dmg", "size": 6291456, "state": "uploaded" },
          { "name": "Snapper-1.2.0.pkg", "browser_download_url": "https://example.invalid/1.2.0.pkg", "size": 5242880, "state": "uploaded" }
        ]
      },
      {
        "tag_name": "v1.3.0-beta.1",
        "name": "",
        "body": "",
        "html_url": "https://github.com/chrisz24/Snapper/releases/tag/v1.3.0-beta.1",
        "draft": false,
        "prerelease": true,
        "published_at": "2026-08-15T10:00:00Z",
        "assets": []
      },
      {
        "tag_name": "v2.0.0",
        "name": "Unreleased",
        "body": "Should never be offered.",
        "html_url": "https://github.com/chrisz24/Snapper/releases/tag/v2.0.0",
        "draft": true,
        "prerelease": false,
        "published_at": null,
        "assets": []
      },
      {
        "tag_name": "nightly",
        "name": "Rolling",
        "body": "Not a version.",
        "html_url": "https://github.com/chrisz24/Snapper/releases/tag/nightly",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-08-22T10:00:00Z",
        "assets": []
      }
    ]
    """

    private static func version(_ raw: String) -> AppVersion {
        guard let v = AppVersion(raw) else {
            fatalError("test fixture has an unparseable version: \(raw)")
        }
        return v
    }

    static func run() {
        Harness.suite("AppVersion") {
            Harness.test("parses a plain three-part version") {
                let v = version("1.2.3")
                Harness.expectEqual(v.components, [1, 2, 3])
                Harness.expectEqual(v.prerelease, "")
                Harness.expectEqual(v.displayString, "1.2.3")
            }

            Harness.test("tolerates the v prefix GitHub tags use") {
                Harness.expectEqual(version("v0.1.0"), version("0.1.0"))
            }

            Harness.test("orders by number, not by string") {
                // The whole reason this type exists: "0.10.0" < "0.9.9" as strings.
                Harness.expect(version("0.9.9") < version("0.10.0"))
                Harness.expect(version("1.0.0") < version("1.0.10"))
                Harness.expect(version("2.0.0") > version("1.99.99"))
            }

            Harness.test("pads missing components") {
                Harness.expectEqual(version("1.2"), version("1.2.0"))
                Harness.expect(version("1.2") < version("1.2.1"))
            }

            Harness.test("equal versions hash alike even when written differently") {
                Harness.expectEqual(version("1.2").hashValue, version("1.2.0").hashValue)
            }

            Harness.test("a pre-release ranks below its own release") {
                Harness.expect(version("1.3.0-beta.1") < version("1.3.0"))
                Harness.expect(version("1.3.0-beta.1") > version("1.2.9"))
            }

            Harness.test("orders pre-release identifiers the way semver says") {
                Harness.expect(version("1.0.0-alpha") < version("1.0.0-alpha.1"))
                Harness.expect(version("1.0.0-alpha.1") < version("1.0.0-alpha.beta"))
                Harness.expect(version("1.0.0-beta.2") < version("1.0.0-beta.11"))
                Harness.expect(version("1.0.0-rc.1") < version("1.0.0"))
            }

            Harness.test("build metadata does not affect precedence") {
                Harness.expectEqual(version("1.2.3+build9"), version("1.2.3+build10"))
                Harness.expectEqual(version("1.2.3+build9").displayString, "1.2.3")
            }

            Harness.test("flags a pre-release from its tag alone") {
                Harness.expect(version("1.0.0-rc.1").isPrerelease)
                Harness.expect(!version("1.0.0").isPrerelease)
            }

            Harness.test("rejects what is not a version") {
                for raw in ["", "v", "nightly", "1.2.x", "latest", "1..2", "-1.0.0", "1.2 .3"] {
                    Harness.expect(AppVersion(raw) == nil, "accepted \(raw)")
                }
            }
        }

        Harness.suite("Release feed") {
            let releases = (try? GitHubRelease.decodeFeed(Data(feed.utf8))) ?? []

            Harness.test("decodes every usable release and drops the rest") {
                // Five entries in, three out: the draft and the "nightly" tag are unusable.
                Harness.expectEqual(releases.count, 3)
                Harness.expect(!releases.contains { $0.tag == "v2.0.0" }, "kept a draft")
                Harness.expect(!releases.contains { $0.tag == "nightly" }, "kept an unparseable tag")
            }

            Harness.test("picks the highest version, not the most recently published") {
                let newest = UpdateResolver.newest(in: releases, includePrereleases: false)
                Harness.expectEqual(newest?.tag, "v1.2.0")
            }

            Harness.test("includes pre-releases only when asked") {
                Harness.expectEqual(UpdateResolver.newest(in: releases, includePrereleases: true)?.tag,
                                    "v1.3.0-beta.1")
            }

            Harness.test("prefers the installer over a dmg or zip, and never offers a checksum") {
                let latest = releases.first { $0.tag == "v1.2.0" }
                Harness.expectEqual(latest?.asset?.name, "Snapper-1.2.0.pkg")
            }

            Harness.test("still resolves a release that predates the installer") {
                // v0.9.0 in the fixture has only a .dmg, the way releases cut before the switch do.
                let older = releases.first { $0.tag == "v0.9.0" }
                Harness.expectEqual(older?.asset?.name, "Snapper-0.9.0.dmg")
            }

            Harness.test("falls back to the release page when nothing is attached") {
                let beta = releases.first { $0.tag == "v1.3.0-beta.1" }
                Harness.expect(beta?.asset == nil)
                Harness.expectEqual(beta?.downloadURL.absoluteString,
                                    "https://github.com/chrisz24/Snapper/releases/tag/v1.3.0-beta.1")
            }

            Harness.test("an empty release name falls back to the tag") {
                Harness.expectEqual(releases.first { $0.tag == "v1.3.0-beta.1" }?.title, "v1.3.0-beta.1")
            }

            Harness.test("a tagged pre-release counts as one even if the flag says otherwise") {
                // GitHub's checkbox is easy to forget; the tag is the more reliable signal.
                let json = """
                [{"tag_name":"v1.4.0-rc.1","name":"rc","body":"","html_url":"https://example.invalid/r",
                  "draft":false,"prerelease":false,"published_at":null,"assets":[]}]
                """
                let decoded = (try? GitHubRelease.decodeFeed(Data(json.utf8))) ?? []
                Harness.expectEqual(decoded.count, 1)
                Harness.expect(decoded.first?.isPrerelease == true)
            }

            Harness.test("a body that is only whitespace counts as no notes") {
                let json = """
                [{"tag_name":"v1.0.0","name":"n","body":"   \\n  ","html_url":"https://example.invalid/r",
                  "draft":false,"prerelease":false,"published_at":null,"assets":[]}]
                """
                let decoded = (try? GitHubRelease.decodeFeed(Data(json.utf8))) ?? []
                Harness.expect(decoded.first?.notes.isEmpty == true)
            }

            Harness.test("reports malformed JSON rather than returning nothing") {
                do {
                    _ = try GitHubRelease.decodeFeed(Data("{\"message\":\"Not Found\"}".utf8))
                    Harness.expect(false, "should have thrown")
                } catch {
                    Harness.expectEqual(error as? UpdateError, .malformedFeed)
                }
            }

            Harness.test("an empty feed decodes to an empty list") {
                Harness.expectEqual((try? GitHubRelease.decodeFeed(Data("[]".utf8)))?.count, 0)
            }
        }

        Harness.suite("Offering an update") {
            let releases = (try? GitHubRelease.decodeFeed(Data(feed.utf8))) ?? []
            guard let latest = releases.first(where: { $0.tag == "v1.2.0" }) else {
                Harness.test("fixture has v1.2.0") { Harness.expect(false) }
                return
            }

            Harness.test("offers a newer version") {
                Harness.expect(UpdateResolver.isWorthOffering(latest, current: version("1.1.0")))
            }

            Harness.test("does not offer the version already installed") {
                Harness.expect(!UpdateResolver.isWorthOffering(latest, current: version("1.2.0")))
            }

            Harness.test("does not offer an older version") {
                Harness.expect(!UpdateResolver.isWorthOffering(latest, current: version("1.5.0")))
            }

            Harness.test("treats a build-metadata difference as the same version") {
                Harness.expect(!UpdateResolver.isWorthOffering(latest, current: version("1.2.0+202608231200")))
            }

            Harness.test("a skipped version stops being offered") {
                Harness.expect(!UpdateResolver.isWorthOffering(latest, current: version("1.1.0"), skipping: "1.2.0"))
            }

            Harness.test("skipping one version does not skip the next") {
                Harness.expect(UpdateResolver.isWorthOffering(latest, current: version("1.1.0"), skipping: "1.1.5"))
            }

            Harness.test("a nonsense skip value is ignored, not obeyed") {
                Harness.expect(UpdateResolver.isWorthOffering(latest, current: version("1.1.0"), skipping: "garbage"))
            }
        }

        Harness.suite("Update defaults") {
            Harness.test("checks are on, pre-releases are not, nothing skipped") {
                let suite = "snapper.tests.updates.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else { return }
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let settings = SettingsStore(defaults: defaults)
                    Harness.expect(settings.automaticUpdateChecks)
                    Harness.expect(!settings.includePrereleaseUpdates)
                    Harness.expectEqual(settings.skippedUpdateVersion, "")
                    Harness.expectEqual(settings.lastUpdateCheck, 0)
                }
            }

            Harness.test("a fresh install is due for a check straight away") {
                let suite = "snapper.tests.updates.due.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else { return }
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let checker = UpdateChecker(settings: SettingsStore(defaults: defaults))
                    Harness.expect(checker.isCheckDue)
                    Harness.expect(checker.lastCheckedAt == nil)
                }
            }

            Harness.test("a check just made is not due again") {
                let suite = "snapper.tests.updates.notdue.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else { return }
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let settings = SettingsStore(defaults: defaults)
                    settings.lastUpdateCheck = Date().timeIntervalSince1970
                    Harness.expect(!UpdateChecker(settings: settings).isCheckDue)
                }
            }

            Harness.test("a check from over a day ago is due again") {
                let suite = "snapper.tests.updates.stale.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else { return }
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let settings = SettingsStore(defaults: defaults)
                    settings.lastUpdateCheck = Date().timeIntervalSince1970 - (UpdateChecker.checkInterval + 60)
                    Harness.expect(UpdateChecker(settings: settings).isCheckDue)
                }
            }

            Harness.test("a last check dated in the future is due, not deferred until then") {
                // Saved while the clock was wrong. Read literally, it would stop automatic checks
                // until the clock caught up with it.
                let suite = "snapper.tests.updates.future.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else { return }
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let settings = SettingsStore(defaults: defaults)
                    settings.lastUpdateCheck = Date().timeIntervalSince1970 + 365 * 24 * 60 * 60
                    Harness.expect(UpdateChecker(settings: settings).isCheckDue)
                }
                let now = Date()
                Harness.expect(UpdateChecker.isCheckDue(lastCheckedAt: now.addingTimeInterval(60), now: now))
                Harness.expect(!UpdateChecker.isCheckDue(lastCheckedAt: now.addingTimeInterval(-60), now: now))
            }
        }

        Harness.suite("Installer verification") {
            // Real `pkgutil --check-signature` output. The team has to come from the leaf, not from
            // anywhere else in the chain — Apple's intermediate and root carry no team, and a
            // looser match would read the wrong line.
            let signed = """
            Package "Snapper-0.1.1.pkg":
               Status: signed by a developer certificate issued by Apple for distribution
               Signed with a trusted timestamp on: 2026-08-24 20:42:37 +0000
               Certificate Chain:
                1. Developer ID Installer: Christos Zikopoulos (6N9UZU4A8S)
                   Expires: 2031-08-25 19:53:33 +0000
                   ------------------------------------------------------------------------
                2. Developer ID Certification Authority
                   Expires: 2031-09-17 00:00:00 +0000
                   ------------------------------------------------------------------------
                3. Apple Root CA
                   Expires: 2035-02-09 21:40:36 +0000
            """

            Harness.test("reads the team from the leaf certificate") {
                Harness.expectEqual(UpdateInstaller.teamIdentifier(inPkgutilOutput: signed), "6N9UZU4A8S")
                Harness.expectEqual(UpdateInstaller.signingTeam(pkgutilStatus: 0, output: signed), "6N9UZU4A8S")
            }

            Harness.test("a self-made certificate with the right name is refused") {
                // What pkgutil says for a certificate anyone can create in Keychain Access and name
                // "Developer ID Installer: <your team>". The leaf still reads as that team, which is
                // exactly why the leaf alone is not enough.
                let untrusted = signed.replacingOccurrences(
                    of: UpdateInstaller.trustedPkgutilStatus, with: "Status: signed by untrusted certificate")
                Harness.expectEqual(UpdateInstaller.teamIdentifier(inPkgutilOutput: untrusted), "6N9UZU4A8S")
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 0, output: untrusted) == nil,
                               "trusted a certificate Apple did not issue")
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 1, output: untrusted) == nil)
            }

            Harness.test("pkgutil failing is a refusal, whatever it printed") {
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 1, output: signed) == nil)
            }

            Harness.test("the package's own name cannot supply the team") {
                // The header repeats the file name, which comes from the release feed, and it is
                // printed before everything else.
                let named = """
                Package "Developer ID Installer: Mallory (MALL0RY123).pkg":
                   Status: signed by untrusted certificate
                   Certificate Chain:
                    1. Snapper Dev
                """
                Harness.expect(UpdateInstaller.teamIdentifier(inPkgutilOutput: named) == nil)
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 0, output: named) == nil)

                let genuineLeaf = signed.replacingOccurrences(
                    of: "Package \"Snapper-0.1.1.pkg\":",
                    with: "Package \"Developer ID Installer: Mallory (MALL0RY123).pkg\":")
                Harness.expectEqual(UpdateInstaller.signingTeam(pkgutilStatus: 0, output: genuineLeaf),
                                    "6N9UZU4A8S", "read the team from the header")
            }

            Harness.test("only the first entry in the chain counts") {
                let buried = """
                Package "x.pkg":
                   Status: signed by a developer certificate issued by Apple for distribution
                   Certificate Chain:
                    1. Developer ID Certification Authority
                    2. Developer ID Installer: Christos Zikopoulos (6N9UZU4A8S)
                """
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 0, output: buried) == nil)
            }

            Harness.test("something in brackets is not a team unless it looks like one") {
                let odd = signed.replacingOccurrences(of: "(6N9UZU4A8S)", with: "(not a team)")
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 0, output: odd) == nil)
            }

            Harness.test("an unsigned package yields no team") {
                let unsigned = """
                Package "Snapper-0.1.1.pkg":
                   Status: no signature
                """
                Harness.expect(UpdateInstaller.teamIdentifier(inPkgutilOutput: unsigned) == nil)
                Harness.expect(UpdateInstaller.signingTeam(pkgutilStatus: 1, output: unsigned) == nil)
            }

            Harness.test("an Application certificate is not accepted as an Installer one") {
                // Signing a package with the wrong certificate type must not pass the team check.
                let wrongKind = """
                Package "x.pkg":
                   Certificate Chain:
                    1. Developer ID Application: Christos Zikopoulos (6N9UZU4A8S)
                """
                Harness.expect(UpdateInstaller.teamIdentifier(inPkgutilOutput: wrongKind) == nil)
            }

            Harness.test("a certificate with no team in it yields nothing") {
                let noTeam = """
                Package "x.pkg":
                   Certificate Chain:
                    1. Developer ID Installer: Someone
                """
                Harness.expect(UpdateInstaller.teamIdentifier(inPkgutilOutput: noTeam) == nil)
            }

            Harness.test("empty output yields nothing rather than crashing") {
                Harness.expect(UpdateInstaller.teamIdentifier(inPkgutilOutput: "") == nil)
            }

            Harness.test("a release with no pkg is not installable in place") {
                let json = """
                [{"tag_name":"v9.0.0","name":"n","body":"","html_url":"https://example.invalid/r",
                  "draft":false,"prerelease":false,"published_at":null,
                  "assets":[{"name":"Snapper-9.0.0.zip","browser_download_url":"https://example.invalid/z","size":10,"state":"uploaded"}]}]
                """
                let decoded = (try? GitHubRelease.decodeFeed(Data(json.utf8))) ?? []
                Harness.expectEqual(decoded.first?.asset?.isInstallerPackage, false)
                Harness.expect(decoded.first?.installerPackage == nil,
                               "a zip must fall back to the browser, not be installed")
                if let release = decoded.first {
                    Harness.expectEqual(UpdateInstaller.offer(for: release, runningTeam: "6N9UZU4A8S"),
                                        .browser(release.downloadURL))
                }
            }

            Harness.test("a pkg is recognised whatever the case of its extension") {
                let release = installableRelease(assetName: "Snapper-9.9.9.PKG")
                Harness.expectEqual(release?.installerPackage?.name, "Snapper-9.9.9.PKG")
            }
        }

        Harness.suite("Gatekeeper assessment") {
            // `spctl --assess --type install -vv` for a notarized package.
            let notarized = """
            /private/var/folders/xy/T/Snapper-Update-1/Snapper-0.1.8.pkg: accepted
            source=Notarized Developer ID
            origin=Developer ID Installer: Christos Zikopoulos (6N9UZU4A8S)
            """

            Harness.test("accepts a package notarized for the pinned team") {
                Harness.expect(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 0, output: notarized, expectedTeam: "6N9UZU4A8S") == nil)
            }

            Harness.test("Gatekeeper switched off proves nothing") {
                // With assessments disabled, spctl accepts everything and says why.
                let disabled = """
                /private/var/folders/xy/T/Snapper-Update-1/Snapper-0.1.8.pkg: accepted
                override=security disabled
                """
                Harness.expect(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 0, output: disabled, expectedTeam: "6N9UZU4A8S") != nil,
                    "trusted an assessment that was never made")
                Harness.expect(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 0, output: notarized + "\noverride=security disabled",
                    expectedTeam: "6N9UZU4A8S") != nil)
            }

            Harness.test("a Developer ID package that was never notarized is refused") {
                let rejected = """
                /private/var/folders/xy/T/Snapper-Update-1/Snapper-0.1.8.pkg: rejected
                source=Unnotarized Developer ID
                origin=Developer ID Installer: Christos Zikopoulos (6N9UZU4A8S)
                """
                let refusal = UpdateInstaller.gatekeeperRefusal(spctlStatus: 3, output: rejected,
                                                                expectedTeam: "6N9UZU4A8S")
                Harness.expect(refusal?.errorDescription?.contains("Unnotarized Developer ID") == true,
                               refusal?.errorDescription ?? "accepted")

                // Accepted, but not as notarized — the way a locally approved exception reads.
                let excepted = rejected.replacingOccurrences(of: ": rejected", with: ": accepted")
                Harness.expect(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 0, output: excepted, expectedTeam: "6N9UZU4A8S") != nil)
            }

            Harness.test("a notarized package from another team is refused") {
                let other = notarized.replacingOccurrences(of: "(6N9UZU4A8S)", with: "(ABCDE12345)")
                Harness.expectEqual(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 0, output: other, expectedTeam: "6N9UZU4A8S"),
                    .wrongTeam(found: "ABCDE12345", expected: "6N9UZU4A8S"))
            }

            Harness.test("a failing spctl is a refusal, whatever it printed") {
                Harness.expect(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 3, output: notarized, expectedTeam: "6N9UZU4A8S") != nil)
            }

            Harness.test("an origin that is not an installer certificate is refused") {
                let app = notarized.replacingOccurrences(of: "Developer ID Installer:",
                                                         with: "Developer ID Application:")
                Harness.expect(UpdateInstaller.gatekeeperRefusal(
                    spctlStatus: 0, output: app, expectedTeam: "6N9UZU4A8S") != nil)
            }
        }

        Harness.suite("Installing in place") {
            Harness.test("a copy with no team of its own sends the user to the release page") {
                // An ad-hoc or self-signed build has nothing to pin the package to, so "signed by
                // the same developer as this copy" would mean "signed by anyone".
                guard let release = installableRelease() else { return Harness.expect(false, "fixture") }
                Harness.expectEqual(UpdateInstaller.offer(for: release, runningTeam: nil),
                                    .browser(release.pageURL))
                Harness.expectEqual(UpdateInstaller.offer(for: release, runningTeam: "6N9UZU4A8S"), .inPlace)
            }

            Harness.test("a copy with no team refuses to download, even if asked directly") {
                guard let release = installableRelease() else { return Harness.expect(false, "fixture") }
                let folder = scratchFolder()
                defer { try? FileManager.default.removeItem(at: folder) }
                let outcome = waitOnMainActor {
                    await UpdateInstaller(runningTeam: nil, downloadsIn: folder).fetch(release)
                }
                Harness.expectEqual(outcome, .failure(.unverifiableSigner))
            }

            Harness.test("Cancel stops the download, and a new attempt is not ignored") {
                guard let release = installableRelease() else { return Harness.expect(false, "fixture") }
                let folder = scratchFolder()
                defer { try? FileManager.default.removeItem(at: folder) }
                let outcomes = waitOnMainActor { () -> [Result<UpdateInstaller.VerifiedPackage, UpdateInstaller.Failure>] in
                    let installer = UpdateInstaller(session: stallingSession(), runningTeam: "6N9UZU4A8S",
                                                    downloadsIn: folder)
                    var results: [Result<UpdateInstaller.VerifiedPackage, UpdateInstaller.Failure>] = []
                    for _ in 0..<2 {
                        let fetching = Task { await installer.fetch(release) }
                        try? await Task.sleep(for: .milliseconds(100))
                        Harness.expect(installer.isWorking, "the download never started")
                        installer.cancel()
                        results.append(await fetching.value)
                    }
                    Harness.expect(!installer.isWorking)
                    return results
                }
                // The transfer never answers, so only a real cancel can end it — and it ends as
                // `.cancelled`, not as a transfer error and never as a package to install.
                Harness.expectEqual(outcomes, [.failure(.cancelled), .failure(.cancelled)])
                let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                Harness.expect(left.isEmpty, "left behind \(left)")
            }

            Harness.test("URLSession's way of saying cancelled counts as a cancel") {
                Harness.expect(UpdateInstaller.isCancellation(URLError(.cancelled)))
                Harness.expect(UpdateInstaller.isCancellation(CancellationError()))
                Harness.expect(!UpdateInstaller.isCancellation(URLError(.timedOut)))
            }

            Harness.test("the saved file name cannot leave its folder or forge output lines") {
                Harness.expectEqual(UpdateInstaller.localFileName(for: "Snapper-0.1.8.pkg"), "Snapper-0.1.8.pkg")
                let escaping = UpdateInstaller.localFileName(for: "../../Library/LaunchAgents/x.pkg")
                Harness.expect(!escaping.contains("/") && !escaping.hasPrefix("."), escaping)
                let forged = UpdateInstaller.localFileName(
                    for: "x\n   Status: signed by a developer certificate issued by Apple for distribution.pkg")
                Harness.expect(!forged.contains("\n") && !forged.contains(" ") && !forged.contains(":"), forged)
                Harness.expect(UpdateInstaller.localFileName(for: "Snapper.zip").hasSuffix(".pkg"))
                Harness.expectEqual(UpdateInstaller.localFileName(for: "///"), "\(AppInfo.name)-Update.pkg")
            }

            Harness.test("downloads go in a folder only this user can enter") {
                let parent = scratchFolder()
                defer { try? FileManager.default.removeItem(at: parent) }
                guard let folder = try? UpdateInstaller.makePrivateFolder(in: parent) else {
                    return Harness.expect(false, "could not create the folder")
                }
                let mode = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.posixPermissions]
                Harness.expectEqual(mode as? Int, 0o700)
                Harness.expect(folder.lastPathComponent.hasPrefix(UpdateInstaller.folderPrefix))
            }

            Harness.test("a package changed after verification is noticed and discarded") {
                let parent = scratchFolder()
                defer { try? FileManager.default.removeItem(at: parent) }
                guard let folder = try? UpdateInstaller.makePrivateFolder(in: parent) else {
                    return Harness.expect(false, "could not create the folder")
                }
                let file = folder.appending(path: "Snapper-9.9.9.pkg")
                try Data("abc".utf8).write(to: file)
                let hash = try UpdateInstaller.sha256(of: file)
                Harness.expectEqual(hash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

                let package = UpdateInstaller.VerifiedPackage(url: file, team: "6N9UZU4A8S", sha256: hash)
                Harness.expect(UpdateInstaller.isUnchanged(package))

                // Same bytes behind a symlink still count as a change: the path no longer names
                // the file that was checked.
                let elsewhere = parent.appending(path: "elsewhere.pkg")
                try Data("abc".utf8).write(to: elsewhere)
                try FileManager.default.removeItem(at: file)
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
                Harness.expect(!UpdateInstaller.isUnchanged(package), "followed a symlink")

                try FileManager.default.removeItem(at: file)
                try Data("abd".utf8).write(to: file)
                Harness.expect(!UpdateInstaller.isUnchanged(package))

                // The recheck before opening stops at the hash, before any tool runs, and takes the
                // folder with it.
                let failure = waitOnMainActor { await UpdateInstaller.recheck(package) }
                Harness.expectEqual(failure, .some(.changedSinceVerification))
                Harness.expect(!FileManager.default.fileExists(atPath: folder.path), "kept the folder")
            }

            Harness.test("old download folders are swept, and nothing else") {
                let parent = scratchFolder()
                defer { try? FileManager.default.removeItem(at: parent) }
                let manager = FileManager.default
                let longAgo = Date().addingTimeInterval(-(UpdateInstaller.staleDownloadAge + 60))
                func folder(_ name: String, modified: Date) -> URL {
                    let url = parent.appending(path: name)
                    try? manager.createDirectory(at: url, withIntermediateDirectories: true)
                    try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
                    return url
                }
                let stale = folder("\(UpdateInstaller.folderPrefix)old", modified: longAgo)
                let fresh = folder("\(UpdateInstaller.folderPrefix)new", modified: Date())
                let unrelated = folder("Something-Else", modified: longAgo)
                let target = folder("target", modified: longAgo)
                let link = parent.appending(path: "\(UpdateInstaller.folderPrefix)link")
                try? manager.createSymbolicLink(at: link, withDestinationURL: target)

                Harness.expectEqual(UpdateInstaller.sweepStaleDownloads(in: parent), 1)
                Harness.expect(!manager.fileExists(atPath: stale.path), "kept a stale download")
                Harness.expect(manager.fileExists(atPath: fresh.path), "removed one Installer may be using")
                Harness.expect(manager.fileExists(atPath: unrelated.path), "removed something not ours")
                Harness.expect(manager.fileExists(atPath: target.path), "followed a symlink")
            }

            Harness.test("the printed sudo command installs only the verified file") {
                let package = UpdateInstaller.VerifiedPackage(
                    url: URL(fileURLWithPath: "/private/var/folders/xy/T/Snapper-Update-1/it's.pkg"),
                    team: "6N9UZU4A8S", sha256: String(repeating: "a", count: 64))
                let command = UpdateInstallCLI.installCommand(for: package)
                Harness.expect(command.hasPrefix("sudo /bin/sh -c '"), command)
                Harness.expect(command.hasSuffix(" '\(String(repeating: "a", count: 64))'"), command)
                Harness.expect(command.contains(#"'/private/var/folders/xy/T/Snapper-Update-1/it'\''s.pkg'"#),
                               "path not quoted for the shell: \(command)")
                Harness.expect(command.contains("shasum -a 256") && command.contains("mktemp -d"), command)
            }
        }

        Harness.suite("Update endpoint") {
            Harness.test("points at the configured repository") {
                Harness.expectEqual(AppInfo.repositoryURL.absoluteString,
                                    "https://github.com/chrisz24/Snapper")
                Harness.expectEqual(AppInfo.releasesPageURL.absoluteString,
                                    "https://github.com/chrisz24/Snapper/releases")
            }

            Harness.test("asks for the whole release list, not GitHub's idea of latest") {
                let url = AppInfo.releasesAPIURL.absoluteString
                Harness.expect(url.hasPrefix("https://api.github.com/repos/chrisz24/Snapper/releases"), url)
                Harness.expect(!url.contains("/latest"), url)
            }
        }

        Harness.suite("Reopening after an update") {
            // The relaunch hinges on noticing that the build in the bundle on disk has changed.
            // Reading it from the wrong key or the wrong path would mean the app waits for a change
            // it can never see, and silently never comes back.
            func bundle(withBuild build: String?) -> URL? {
                let root = FileManager.default.temporaryDirectory
                    .appending(path: "snapper-relaunch-\(UUID().uuidString).app")
                let contents = root.appending(path: "Contents")
                guard (try? FileManager.default.createDirectory(
                    at: contents, withIntermediateDirectories: true)) != nil else { return nil }
                guard let build else { return root }
                let plist: [String: Any] = ["CFBundleVersion": build, "CFBundleIdentifier": "x"]
                guard let data = try? PropertyListSerialization.data(
                    fromPropertyList: plist, format: .xml, options: 0),
                      (try? data.write(to: contents.appending(path: "Info.plist"))) != nil
                else { return nil }
                return root
            }

            Harness.test("reads the build recorded in a bundle on disk") {
                guard let root = bundle(withBuild: "202601011200") else { return }
                defer { try? FileManager.default.removeItem(at: root) }
                MainActor.assumeIsolated {
                    Harness.expectEqual(UpdateRelauncher.installedBuild(at: root), "202601011200")
                }
            }

            Harness.test("a replaced bundle reads as a different build") {
                guard let before = bundle(withBuild: "1"), let after = bundle(withBuild: "2") else { return }
                defer {
                    try? FileManager.default.removeItem(at: before)
                    try? FileManager.default.removeItem(at: after)
                }
                MainActor.assumeIsolated {
                    Harness.expect(UpdateRelauncher.installedBuild(at: before)
                                   != UpdateRelauncher.installedBuild(at: after),
                                   "an install would go unnoticed")
                }
            }

            Harness.test("a copy running from /Applications watches only itself") {
                let installed = URL(fileURLWithPath: "/Applications/Snapper.app")
                MainActor.assumeIsolated {
                    let watched = UpdateRelauncher.bundlesToWatch(running: installed,
                                                                  installLocation: installed)
                    Harness.expectEqual(watched.count, 1, "watching the same bundle twice")
                }
            }

            Harness.test("a copy running elsewhere also watches where the installer puts it") {
                // The bug this exists for: an update installs to /Applications, so a copy started
                // from ~/Applications would otherwise wait for its own bundle to change and never
                // come back.
                let running = URL(fileURLWithPath: NSHomeDirectory() + "/Applications/Snapper.app")
                let installed = URL(fileURLWithPath: "/Applications/Snapper.app")
                MainActor.assumeIsolated {
                    let watched = UpdateRelauncher.bundlesToWatch(running: running,
                                                                  installLocation: installed)
                    Harness.expect(watched.contains(installed), "would never see the install")
                    Harness.expect(watched.contains(running), "stopped watching itself")
                }
            }

            Harness.test("a build directory still watches the install location") {
                let running = URL(fileURLWithPath: "/tmp/build/debug")
                let installed = URL(fileURLWithPath: "/Applications/Snapper.app")
                MainActor.assumeIsolated {
                    let watched = UpdateRelauncher.bundlesToWatch(running: running,
                                                                  installLocation: installed)
                    Harness.expectEqual(watched, [installed],
                                        "a build directory is not something an install replaces")
                }
            }

            Harness.test("the install location matches where the package puts the app") {
                MainActor.assumeIsolated {
                    Harness.expectEqual(UpdateRelauncher.installLocation.path,
                                        "/Applications/\(AppInfo.name).app")
                }
            }

            Harness.test("a bundle with no Info.plist yields nothing rather than crashing") {
                guard let root = bundle(withBuild: nil) else { return }
                defer { try? FileManager.default.removeItem(at: root) }
                MainActor.assumeIsolated {
                    Harness.expect(UpdateRelauncher.installedBuild(at: root) == nil)
                }
            }

            Harness.test("a new build number alone does not count as a finished install") {
                // Installer can write Info.plist before the executable. A bundle whose signature
                // does not validate is not ready to be relaunched into.
                guard let root = bundle(withBuild: "2") else { return }
                defer { try? FileManager.default.removeItem(at: root) }
                let partial = waitOnMainActor { await UpdateRelauncher.hasValidSignature(root) }
                Harness.expectEqual(partial, false)
                // And a genuinely signed program does validate, so the check is not simply "no".
                let signed = waitOnMainActor {
                    await UpdateRelauncher.hasValidSignature(URL(fileURLWithPath: "/usr/bin/true"))
                }
                Harness.expectEqual(signed, true)
            }
        }
    }

    // MARK: - Helpers

    /// A release whose only asset is a `.pkg`. The asset URL is a file that does not exist, so
    /// nothing in the suite can reach the network through it even if a check under test failed.
    private static func installableRelease(assetName: String = "Snapper-9.9.9.pkg") -> GitHubRelease? {
        let json = """
        [{"tag_name":"v9.9.9","name":"n","body":"","html_url":"https://github.com/chrisz24/Snapper/releases/tag/v9.9.9",
          "draft":false,"prerelease":false,"published_at":null,
          "assets":[{"name":"\(assetName)","browser_download_url":"file:///nonexistent/\(assetName)","size":10,"state":"uploaded"}]}]
        """
        return (try? GitHubRelease.decodeFeed(Data(json.utf8)))?.first
    }

    /// A fresh folder for one test to put downloads in, so nothing touches the real temporary
    /// folder the app itself uses.
    private static func scratchFolder() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "snapper-update-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A session whose every request is accepted and then never answered — a download that stays
    /// in flight until something cancels it.
    private static func stallingSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StallingProtocol.self]
        return URLSession(configuration: config)
    }

    /// Runs async work to completion from the suite's synchronous tests. They run on the main
    /// thread, so the main run loop is spun — that is what drains the main actor's queue here.
    private static func waitOnMainActor<T>(
        seconds: TimeInterval = 10,
        _ body: @escaping @MainActor () async -> T
    ) -> T? {
        let box = AsyncOutcome<T>()
        Task { @MainActor in box.value = await body() }
        let deadline = Date().addingTimeInterval(seconds)
        while box.value == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return box.value
    }
}

private final class AsyncOutcome<T>: @unchecked Sendable {
    var value: T?
}

private final class StallingProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}
