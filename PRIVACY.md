# Snapper privacy policy

**Effective:** 3 December 2026 · **Version:** 1.1

Snapper is a macOS menu bar app made by Chris Zikopoulos. Questions:
[open an issue](https://github.com/chrisz24/Snapper/issues).

- **Your screenshots and recordings stay on your Mac.** Captures, the sound in them, the text read from them, and the capture history
  are never sent anywhere. Text recognition runs on your Mac.
- **No accounts, analytics, ads, crash reporting or tracking.**
- **One thing uses the network: updates.** About once a day Snapper downloads a short list of
  versions from `updates.chrisziko.net`, and it downloads an update when you install one, or
  automatically if you turn that on. The request carries the app's name and version and, like any web
  request, your IP address. No system profile is sent. The server is run by the app's author on Amazon
  Web Services and keeps no log of these requests. Turn the checks off in **Settings → About**.

## What is stored, and where

| What | Where | How long |
| --- | --- | --- |
| Captures you save | The folder you choose | Until you delete them |
| Captures you did not save | `~/Library/Application Support/com.zikopoulos.snapper` | About a week |
| Capture history and thumbnails | The same folder | Until you clear it or it ages out; can be turned off |
| Settings | `~/Library/Preferences/com.zikopoulos.snapper.plist` | Until you uninstall |

**Settings → About → Uninstall** removes all of this except the captures you saved.

## Permissions

- **Screen Recording**: needed to capture the screen, and to record the sound your
  Mac is playing if you turn that on. Asked for on first launch.
- **Microphone**: only if you choose one for a recording, and used only while recording.
- **Desktop, Documents and Downloads**: asked for by macOS only if you save captures there.
- **Open at login**: optional, off unless you turn it on.

## Third-party code

Snapper includes [Sparkle](https://sparkle-project.org), which does the update check and install above
and nothing else.

Changes to this policy get a new version and date here; earlier versions are in the repository's
history.
