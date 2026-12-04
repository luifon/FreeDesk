# FreeDesk

A macOS desktop app built for Nucleus: a notch bar now, and a Dock
replacement with workspaces and widgets in later parts.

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

Work in progress. The repo was named notch-widget before the rename to
FreeDesk.

## Requirements

- macOS 14 or later
- Xcode with Swift 6 (the package uses Swift Testing)

FreeDesk is built from source only. There are no notarized releases.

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
- **Microphone, Automation (Spotify)**: asked by later parts when the feature
  is first used.
- **Accessibility**: the Dock uses it for badges, New Window, bringing a
  process forward, keeping windows above the Dock, and closing, minimizing
  and raising windows from the previews. **Screen Recording**: images in the
  window previews (without it the previews show titles only). They have no
  prompt string in the bundle; grant them in System Settings → Privacy &
  Security.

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
problem is not applied, and Settings shows the problem and its line. Format,
rules and an example: `docs/config.md`, `docs/config.schema.json`,
`docs/examples/config.example.json`.

## Package layout

- `app/Sources/FreeDeskCore`: logic without AppKit UI, unit-tested: the
  configuration model, validation and migration (`Config/`), the JSON parser
  and printer that keep key order and line numbers (`JSON/`), and the file
  watcher and configuration store (`Files/`).
- `app/Sources/FreeDeskApp`: the AppKit app (executable `FreeDesk`); the
  Settings window is in `Settings/`, the app's configuration owner in `Config/`.
- `app/Tests/FreeDeskCoreTests`: Swift Testing tests for `FreeDeskCore`.
- `launchd/`: the launchd job template that `tools/install-launchd.sh` fills in.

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
