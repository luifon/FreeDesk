# FreeDesk

A standalone macOS app. It replaces the macOS Dock with its own Dock, which
shows apps, app instances, widgets and workspaces, and it draws a bar in the
menu bar around the camera cutout (the notch). It needs no other program;
some optional widgets read data that another program writes.

The Dock shows the pinned and running apps of the active workspace with
badges, a right-click menu and window previews, followed by widget tiles.
A click on a tile opens its panel. The built-in widgets are calendar, system
status, city clocks, focus timer, controls and dictation, screenshots, quick
note, quick actions, workspaces and Spotify. FreeDesk also keeps a list of things to do ("Needs me",
`docs/needs-me.md`), and the Agents widget lists the sessions of the Orca
coding-agent app that wait for you (`producers/agents/README.md`). Programs
outside FreeDesk add more widgets through files in the `freedesk.widget/1`
format (`docs/widgets.md`); the weather producer in `producers/weather` is
one, and a personal task system such as Nucleus can be another (for
example as the source of the Needs me list, `docs/needs-me.md`).

The optional [AI usage widget](docs/ai-usage.md) shows the weekly quota
remaining for Claude Code and Codex.

Settings › Widget gallery shows every widget with a sample of its tile, what
it does and what it needs, and adds it to or removes it from each
workspace's Dock; the Dock's right-click menu opens it (Add widgets…). The
"+ widget" tile at the end of each Dock opens the same list above the Dock;
the first start of a new install opens it once. A workspace switch (Work,
Personal, …) minimizes the windows of the other workspace and restores the
windows of the new one on every display.
Details: `docs/dock.md`, `docs/workspaces.md`, `docs/widgets.md`, `docs/style.md` (colors) and one file
per widget in `docs/`.

The notch bar sits in the menu bar around the camera cutout. It shows the
next meeting with its calendar's color, and its background shows how close
the meeting is: black when far, amber at 15 minutes or less, red at 5 minutes
or less and while the meeting is live. A red bar flashes until you click the
meeting's card. While a dictation runs, the bar shows the recording state.
Hover over it to open a panel below the notch with pages for meetings, news,
weather and finance. Details: `docs/notch.md`.

Meeting data comes from EventKit, so FreeDesk reads every calendar in the
macOS Calendar app (iCloud, Google, Exchange, CalDAV, local) without setup per
provider.

## Status

In daily use on one Mac. The repo was named
notch-widget before the rename to FreeDesk. The bundle id is still
`com.notchwidget.dev`, so that the privacy grants of the earlier app stay
valid.

## Requirements

- macOS 14 or later
- Xcode with Swift 6 for source builds

## Packages and updates

[GitHub Releases](https://github.com/luifon/FreeDesk/releases) hosts Apple
silicon ZIP packages. Extract FreeDesk.app to a writable Applications
folder before launching it. The packages are self-signed and have no Apple
notarization. Gatekeeper may block the first launch. The source build
instructions below remain available.

Right-click the Dock background and choose **Dock Settings… → About**.
Click **Check for Updates…** to check the latest stable GitHub release.
FreeDesk starts Sparkle only when you click. There are no scheduled checks,
automatic downloads or automatic installs. You decide whether to install
an offered update. FreeDesk verifies the feed and ZIP signatures before
extraction. Updating replaces the app bundle, including its bundled scripts.
Separate producer jobs and the files in Application Support stay in place.

**Upgrading from 0.1.0** — That version checks automatically by default.
Uncheck **Automatically Update FreeDesk** in its Dock menu to stop checks.
The feed sends 0.1.0 users to the release page for a manual download.
Quit FreeDesk and replace the old app in the same location before relaunching.

### Publishing a stable version

On the release Mac, use a clean checkout of the commit tagged on GitHub.
The release key lives in the macOS Keychain under `dev.freedesk.app`.
The package script builds into `app/FreeDesk.app` and verifies both assets.

```sh
tag=$(git describe --tags --exact-match --match 'v[0-9]*')
./app/tools/package-release.sh "$tag"
gh release create "$tag" --verify-tag --generate-notes \
  "app/.build/releases/$tag/FreeDesk-${tag#v}-arm64.zip" \
  "app/.build/releases/$tag/appcast.xml"
```

Use stable tags such as `v0.1.1`. The numeric portion sets both bundle
versions. Publish both assets together so the latest feed always points
to a versioned package.

## Build and run

One time, create the self-signed signing identity:

```sh
./app/tools/codesign/create-identity.sh
```

The first build that uses it shows "codesign wants to use your confidential
information stored in your keychain". Click **Always Allow**.

Build, then install the launchd job that starts FreeDesk at login:

```sh
./app/tools/build-app.sh        # builds and signs app/FreeDesk.app
./tools/install-launchd.sh      # installs dev.freedesk.app and starts FreeDesk
```

After a later rebuild, restart the running app:

```sh
launchctl kickstart -k gui/$(id -u)/dev.freedesk.app
```

### Turning FreeDesk off

FreeDesk hides the macOS Dock while it runs and restores your earlier macOS
Dock settings when it quits (after a crash, its helper `FreeDeskDockGuard`
restores them). Install the two commands once:

```sh
./tools/install-commands.sh     # installs freedesk-off and freedesk-on to ~/.local/bin
```

`freedesk-off` stops FreeDesk, keeps it from starting at login and brings
the macOS Dock back; `freedesk-on` reverses it. "Turn off FreeDesk…" in the
notch's and the Dock's right-click menus does the same as `freedesk-off`.
Details: [docs/dock.md](docs/dock.md).

FreeDesk writes its log to `~/Library/Logs/FreeDesk/freedesk.log` and keeps its
files in `~/Library/Application Support/FreeDesk/`.

Run the unit tests:

```sh
cd app && swift test
```

## Permissions

macOS records each privacy grant for the bundle id and the signing
certificate. Because the build always signs with the same certificate, a
grant stays valid after a rebuild. A build signed with a different
certificate, or with a different bundle id, makes macOS ask again.

- **Calendars**: asked on the first start. Allow it to see meetings.
- **Microphone**: asked at the first dictation (`docs/controls.md`).
- **Automation (Spotify)**: asked at the first read of the Spotify widget
  (`docs/spotify.md`).
- **Notifications**: the focus timer shows a banner at the end of a phase
  (`docs/focus.md`).
- **Accessibility**: the Dock uses it for badges, New Window, bringing a
  process forward, keeping windows above the Dock, and closing, minimizing
  and raising windows from the previews; workspaces use it to minimize and
  restore windows; dictation uses it to paste the text. **Screen Recording**:
  images in the window previews (without it the previews show titles only).
  They have no prompt string in the bundle; grant them in System Settings →
  Privacy & Security.

## How it draws on the notch

macOS keeps the menu bar in front of normal windows, so a normal window
cannot draw the strip beside the notch. FreeDesk uses the private
CoreGraphics/SkyLight "Spaces" API (`app/Sources/FreeDeskApp/CGSSpace.swift`)
to place its window in a space at a level above the menu bar. boring.notch
uses the same technique. Because it uses private APIs, this app cannot ship on
the Mac App Store.

## Configuration

Every setting is in `~/Library/Application Support/FreeDesk/config.json`
(created with defaults at the first start). The Settings window edits the same
values: open FreeDesk again while it runs, or right-click the notch bar →
Settings…. An edit in either one appears in the other at once; a file with a
problem is not applied, and Settings shows the problem and its line. A key
that this version does not know is not a problem: FreeDesk keeps it in the
file, Settings shows it as a warning, and a save from Settings writes it back
unchanged. Format,
rules and an example: `docs/config.md`, `docs/config.schema.json`,
`docs/examples/config.example.json`.

## Package layout

- `app/Sources/FreeDeskCore`: logic without AppKit UI, unit-tested: the
  configuration model, validation and migration (`Config/`), the JSON parser
  and printer that keep key order and line numbers (`JSON/`), the file
  watcher and configuration store (`Files/`), the Dock model (`Dock/`), the
  macOS Dock backup and restore (`MacDock/`), window previews (`Windows/`),
  workspaces (`Workspaces/`), the widget format (`Widgets/`), the notch rules
  (`Notch/`) and one folder per built-in widget.
- `app/Sources/FreeDeskApp`: the AppKit app (executable `FreeDesk`): the
  notch, the Dock (`Dock/`), previews (`Windows/`), workspaces
  (`Workspaces/`), the widget host and built-in widgets (`Widgets/`), the
  Settings window (`Settings/`) and the app's configuration owner (`Config/`).
- `app/Sources/FreeDeskDockGuard`: a helper process that restores the macOS
  Dock settings and the microphones when FreeDesk stops without cleaning up.
- `app/Sources/FreeDeskPrivateApi`: the private API declarations (see
  License).
- `app/Tests/FreeDeskCoreTests`: Swift Testing and XCTest tests for
  `FreeDeskCore`.
- `producers/weather`: the program that writes the weather widget file.
- `producers/agents`: the program that writes the Agents widget file from
  Orca (`producers/agents/README.md`).
- `launchd/`: the launchd job template that `tools/install-launchd.sh` fills in.
- `tools/`: install scripts, `freedesk-off` and `freedesk-on`, and the secret
  scan.

## Secret scanning

A pre-commit hook blocks personal information from entering this public repo.
Install it after cloning:

```sh
./tools/install-hooks.sh
```

It scans staged changes for generic personal data (emails, phone numbers,
home paths), `.env` values and personal skill names. See
`tools/check-secrets.sh`. Names, companies and other denylisted terms are
scanned by a machine-wide commit guard outside this repo
(`~/.config/commit-guard`, run from the global git hooks), which also checks
file paths and commit messages. Runtime files such as `config.json` and
`*.widget.json` are in `.gitignore`; committed examples end in `.example.json`
and contain synthetic data only.

## License

MIT, except `app/Sources/FreeDeskApp/CGSSpace.swift`, which is MPL-2.0
(derived from boring.notch). The declaration in
`app/Sources/FreeDeskPrivateApi/include/FreeDeskPrivateApi.h` is copied from
AeroSpace (MIT) and keeps its license notice. See [LICENSE](LICENSE).
