# Changelog

Notable changes per release. `scripts/release.sh` reads the section matching the version it is
publishing and uses it as the release notes, so what is written here is what people see on GitHub.

## 0.3.1

- **Quieter text capture.** Selecting an area for text recognition now plays a soft pop.
  Screenshots keep their shutter sound. Turn off **Play capture sounds** in Settings → General to mute both.
- **Updated license.** Starting with 0.3.1, the official, unmodified app is free for personal use
  and for your own work, including paid work. The source is available for inspection.
  Earlier MIT releases keep their original terms. [Read the full license](https://github.com/chrisz24/Snapper/blob/v0.3.1/LICENSE).

## 0.3.0

- **Screen recording.** ⇧⌘6 records an area, a window or the whole screen, as a video or a GIF. Add your
  Mac's sound or a microphone, show the pointer and highlight clicks, and pause, restart or throw it
  away while it runs. Snapper's own controls are never in the picture.
- **New permission: microphone.** macOS asks only if you choose to record one. Recordings stay on your Mac.
- **Trim a recording** by clicking its preview: cut the ends, remove the sound, or make a GIF of part of it.
- **Annotations can be changed after you draw them.** Select one, or ⌘-click it with any tool, to move,
  resize, recolor, duplicate, reorder or delete it. Double-click text to edit it.
- **New tools:** numbered counters, spotlight, filled rectangles, and backgrounds with padding, rounded
  corners, shadow, fixed shapes and presets you can save.
- **More styles:** four arrows including curved and double-headed, seven for text, and four for
  redaction — pixelate, secure blur, smooth blur and black out — with adjustable strength.
- **The highlighter snaps to words**, and the pencil smooths out the wobble.
- **Combine images** by dropping or pasting them, and rotate, flip or resize the picture.
- **Crop** has handles, fixed shapes, edge snapping and Auto-Balance.
- **Single-key shortcuts** for every tool, 1–6 for size, zoom, more colors with an eyedropper, drop
  shadows, sharing, and dragging the result straight into another app.
- **Pixelation is randomized**, so what is under it cannot be worked back by trial and error.

## 0.2.0

- **Updates install themselves.** Snapper now finds, downloads and installs a new version in place and
  reopens, with no installer to click through. Check for Updates… is still in the menu bar, and
  **Settings → About** can install updates automatically if you would rather not be asked. Every
  update's signature is verified before it is installed. Copies older than this one are offered it
  the old way, through the installer, one last time.
- **Clicking the preview opens Snapper's own markup editor.** Settings → General switches clicks back
  to Preview if you prefer that.
- **More quick actions.** ⌘⎋ dismisses the preview. Save to Default Folder, Reveal in Finder and Open
  in Preview can have shortcuts too; those are off until you turn them on.
- **Better text recognition layout.** Text in columns is read a column at a time, and hyphens that
  belong to the text, as in web addresses and compound words, are kept.
- **Clearer help when Screen Recording is switched on but macOS still refuses it.**
- Fixes throughout capture, markup, history, shortcuts and uninstalling.

## 0.1.8

- **Update checks keep going** while Snapper stays open, and run again when your Mac wakes.

## 0.1.7

- **A Place tool in the markup palette.** Select it and a click puts down whatever shape you last
  drew — the first click is where the shape starts, the second finishes it, so an arrow's tail lands
  exactly where you put it. The tooltip and the footer name the shape it will place.
- **Arrows taper**, from nearly a point at the tail to full width at the head, instead of being a
  line of one thickness with a triangle stuck on the end.

## 0.1.6

- **A text grab no longer produces a screenshot.** ⇧⌘O read the text and then left the captured
  image in the corner with its quick actions, which is a surprise when what you asked for was text.
  The image is no longer kept or previewed by default, and the file it was read from is discarded
  once the text has been taken rather than waiting a week to be cleaned up — recognition works from
  the image in memory, so nothing needed it. **Settings → Text → After reading** turns the preview
  back on for anyone who wants both.
- **Uninstalling no longer deletes your signing credentials.** It removed the app's whole Application
  Support folder, which is also where the Developer ID private keys and the signing keychains'
  passwords live on a machine with no Xcode. The passwords are randomly generated and stored nowhere
  else, so this could not be undone — the certificates had to be re-issued by Apple. The folder is
  now emptied rather than removed, keeping those two directories, and the uninstall says so. Nobody
  but a developer of Snapper itself has them, so an ordinary uninstall still leaves nothing behind.

## 0.1.5

- **Reopening after an update now works wherever the app is kept.** 0.1.4 watched the running copy's
  own bundle for the new version, but an update installs to /Applications — so a copy started from
  somewhere else waited for a change that was landing at a different path and never reopened, which
  was the one thing that change existed to fix. It now also watches where the installer puts the
  app, and reopens whichever copy the update actually replaced.

## 0.1.4

- **Snapper reopens itself after installing an update.** Installing used to quit the app and leave
  reopening to you — whether the install had succeeded, failed, or been cancelled. The running copy
  now waits for the new version to actually land and relaunches into it. Cancel the installer and
  nothing changes: the copy you were using carries on.
- **Updates can be installed from the command line**, which matters on a machine where the menu bar
  icon is the thing you cannot see:

  ```
  Snapper.app/Contents/MacOS/Snapper --install-update
  ```

  It runs the same checks as the in-app updater — signed with a Developer ID, signed by the same
  team as your copy, and accepted by macOS — and refuses anything that fails. Add
  `--download-only` to verify and print a `sudo installer` command instead of opening anything.

## 0.1.3

- **The menu bar icon can be switched off**, in Settings → General → Menu bar. Until now there was
  no setting for it, and no way to tell "switched off" apart from macOS having quietly dropped the
  icon for want of room — which it does once enough apps live up there, and almost always on a
  notched display. Both look like an app that failed to start. `--menu-bar-status` answers the other
  half by asking macOS whether it will accept a status item at all. Hiding the icon is safe because
  opening Snapper brings up Settings, which is stated where you switch it off.
- **Markup shapes can be placed by clicking**, not only by dragging. The first click fixes where the
  shape starts, the pointer previews it, and a second click finishes it — so an arrow's tail lands
  exactly where you put it rather than wherever a drag happened to begin. Clicking the same spot
  again abandons it. Dragging works exactly as before, and freehand, text and crop still need it.
- **Markup opens with the tool you used last** instead of resetting to the arrow every time.
- **Closing markup keeps the edits.** Markup used to be a dead end: unless you copied or saved from
  inside the editor, closing the window left you carrying on with the unmarked original. The
  annotations are now flattened into the capture when the editor closes, and the preview comes back
  with them in place, so the quick actions, text recognition and the history entry all work on what
  you just drew. A capture still waiting in scratch is replaced; one you had already saved to your
  own folder is left untouched, and the edited version becomes a new capture instead.

## 0.1.2

- **The shortcut hints under a preview no longer collapse on a tall screenshot.** The row was held
  to the thumbnail's width, and a portrait capture makes that thumbnail narrower than the hints
  themselves — so "Copy", "Save" and "Delete" were squeezed until each wrapped one letter per line,
  and the pill then spilled out of the panel and was cut off. The row keeps its own width now and
  the panel widens to suit it.
- **"Open at login" can be switched on again.** The switch was disabled whenever macOS reported no
  login item registered — which is what it reports for an app that has never registered one. So it
  was greyed out because nothing was registered, and nothing could be registered because it was
  greyed out, while the caption told you to move an app that was already in the right place. If a
  registration is refused you now get the reason macOS gave.
- **Added Uninstall**, in Settings → About. It lists what it will remove — settings, capture
  history, caches, the login item, the app itself — with sizes, before it touches anything. Two
  things it tells you rather than pretending: Screen Recording has to be withdrawn by hand, because
  no app may revoke that for itself, and a copy installed by the package lives in /Applications
  owned by root, so moving it to the Trash needs Finder and your password.
- **Opening Snapper while it is already running opens Settings.** macOS does not start a second
  copy, it notifies the running one — and a menu-bar app has no window to raise, so the app
  appeared to ignore being opened at all.
- **Updates install in place.** "Install" downloads the package, checks it is signed by the same
  developer as your copy and accepted by macOS, then hands it to the system installer — no browser,
  no manual download. macOS still asks for your password, because the app lives in /Applications and
  only the system can replace it.

## 0.1.1

- **Setup no longer skips itself when you quit to grant Screen Recording.** macOS only applies that
  permission to a new launch, so quitting is a step in the middle of setup — but the app treated the
  window closing as "setup finished" and came back with the remaining steps reachable only from the
  menu bar.
- **Added a "Quit & Reopen" button** to the Screen Recording step, so the required restart is one
  click instead of something you have to work out and do by hand. Setup resumes where it left off.
- **`--self-test` no longer changes your settings.** It pointed the save folder at its own sandbox
  and muted the shutter, and left both that way — so running a diagnostic quietly reconfigured where
  your screenshots went.
- Added `make reset-settings`, which clears stored preferences so the next launch behaves like a
  genuine first run. Uninstalling the app never did this: preferences live in your home folder, not
  in the app.

## 0.1.0

First public release.

- **Capture** — selection, window, and full screen, using macOS's own selection UI so the
  crosshair, loupe, live dimensions, space-to-toggle-window and Esc-to-cancel all behave as
  expected.
- **Text recognition** — drag a selection and get its text on the clipboard, with three line-break
  modes including wrap-aware paragraph rejoining.
- **Quick actions** — copy, save, read text, mark up, or discard a capture while its preview is
  still on screen.
- **Markup** — arrows, boxes, ellipses, freehand, highlighter, text, crop, and pixelated redaction.
- **History** — recent captures stay reachable from the menu bar for a week.
- **Check for Updates** — asks GitHub once a day whether a newer release exists; nothing is
  downloaded without you choosing to.
