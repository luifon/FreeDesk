# Controls widget (`controls`) and dictation

A built-in widget with three controls: the microphone of every app, the
sound output, and dictation. Add `controls` to a workspace's `widgets` to
show its tile. The dictation keys and the microphone mute work in every
workspace, also where no Dock shows the tile: FreeDesk starts the widget at
launch.

## Tile

A 52-point tile with four cells:

| Cell | Color | Meaning |
|---|---|---|
| microphone | red fill | every input device is muted by FreeDesk |
| microphone | amber fill | the mute is on but an input still passes sound; or a device keeps FreeDesk's mute until it is connected again; or `mic-mute.json` cannot be written |
| speaker | none | the sound output (the panel lists the devices) |
| `pt`, `en` | red fill | recording in that language |
| `pt`, `en` | amber fill | that recording is being transcribed |
| `pt`, `en` | amber border | macOS Secure Input pauses the dictation keys (see below) |

While recording or transcribing, the tile is 92 points wide and shows the
elapsed time at the right of the cells (red while recording, amber while
transcribing). A click opens the panel. The tool tip lists the microphone
state, the sound output and the dictation state.

## Panel

- **Microphone (every app)**: On / Muted. Mute silences every channel of
  every input device: the device's mute control; otherwise the mute of
  every channel; otherwise the device's input volume set to 0; otherwise,
  per channel, its mute or its volume. Before any change, FreeDesk writes
  the earlier values to `mic-mute.json`; when that write fails, nothing is
  muted and the panel says why. Devices that connect while muted are muted
  too, and an input that another app turns up again is muted again. Unmute
  puts back each device's earlier values; a value that CoreAudio refuses,
  or a device that is not connected, stays in `mic-mute.json` and is put
  back when the device connects or at the next start. A line under the
  button stays while an input still passes sound ("Still live: …") or a
  device keeps FreeDesk's mute ("Still muted by FreeDesk until connected:
  …").
- **Sound output**: the devices that macOS's Sound settings offer as
  outputs, the current one marked "✓ in use". **Use** makes a device the
  default output. The alert-sound device moves with it only when it was the
  same device as the earlier default output.
- **Dictation**: the keys, the `pt` and `en` buttons, the recording state
  with the elapsed time, the last result, and which path receives the keys.
  The buttons close the panel first, so the app that had focus gets the
  text. A transcript that was not pasted (see Secure Input) is shown with
  a **Copy** button.

## Dictation

The keys are `dictation.pt` and `dictation.en` (Settings › Dictation;
defaults ⌥Space and ⌥⇧Space). The command is `dictation.command` in
`config.json` (an empty list turns dictation off). FreeDesk registers the
keys only while a command is set, so with dictation off ⌥Space and ⌥⇧Space
stay free for other apps.

1. A dictation key or button runs `<command> start`. The key sets the
   language. FreeDesk reads the command once, here: a change in Settings
   during the recording does not change which program stops it.
2. Either key runs `<command> stop <lang>` with the language of the key that
   started the recording. A stop pressed while `start` still runs is sent
   when `start` has ended. Key presses are ignored until `stop` ends.
3. FreeDesk puts the command's standard output on the clipboard (trailing
   white space removed, leading white space kept), posts ⌘V to the paste
   target, and puts the earlier clipboard contents back 0.4 s later. When the
   clipboard changed in those 0.4 s, the newer contents are kept. A second
   paste in those 0.4 s keeps the first saved contents, and quitting
   FreeDesk in that time puts them back at once. Empty output shows "No
   speech detected".
4. The paste target is the app that had keyboard focus at the last key or
   button press of this dictation; for a button in a FreeDesk panel (a pt /
   en button, a quick action), the app that had focus before the panel
   opened. When that app has focus at the end of the transcription, the
   text is pasted. When FreeDesk has focus (a panel is open), FreeDesk
   brings the target app to the front (1 s at most) and then pastes. When
   another app has focus (the person clicked into it, on any display), the
   text is not pasted and is kept with a **Copy** button: "the focus moved
   from <target> to <app>". The check is per app, not per window.

Time limits: 15 s for `start`, 600 s for `stop` (transcription). The
command runs in its own process group: at a time limit the whole group is
ended (for example a transcriber that the script started). Output over
4 MiB is an error, never a cut transcript.

The command is a program and its arguments, never a shell line; `~/` is
expanded, and a plain name is looked up in `PATH`, `~/.local/bin`,
`/opt/homebrew/bin` and `/usr/local/bin`. The recorder runs as FreeDesk's
child, so macOS asks for the **Microphone** permission for FreeDesk before
the first recording. Pasting needs **Accessibility**; without it the text is
not pasted, the clipboard is not changed, and the panel offers **Copy**.

If FreeDesk quits during a recording, it runs `<command> stop <lang>` in its
own session so the recorder does not keep running; the text is not pasted.

### How FreeDesk receives the keys

1. Each key is registered with Carbon's `RegisterEventHotKey` (no
   permission). macOS 27.2 accepts ⌥Space and ⌥⇧Space.
2. When macOS refuses a key (macOS 15 and later can refuse keys whose only
   modifiers are Option and Shift), FreeDesk reads it with a `CGEventTap`
   that removes the key's events, so the focused app does not also get them.
   This needs Accessibility.

The log (`dictation: pt key ⌥Space via hotkey`) says which path is active.
The panel does not show the path; it shows a red line "Keys not registered:
pt" only when a configured key has neither path.
`FREEDESK_DICTATION_KEYS=tap` uses the event tap for both keys. When the
event tap cannot start (no Accessibility), FreeDesk checks the permission
every 3 seconds and starts the tap once it is granted.

### Secure Input

While an app holds macOS Secure Input (a password field, some terminals),
a dictation key starts no recording, on both paths. (On macOS 27.2 an event
tap receives no keys then, while a Carbon hotkey still does; FreeDesk checks
`IsSecureEventInputEnabled()` at every key press.) The tile draws an amber
border on `pt` and `en` and the panel says "Secure Input on (held by
<app>): ⌥Space and ⌥⇧Space paused". The `pt` and `en` buttons still start a
recording. No transcript is pasted while Secure Input is on: the clipboard
is not changed and the panel shows the text with **Copy**.

## Recording state for the notch

`ControlsCenter.shared.phase` (a Combine `CurrentValueSubject<DictationPhase,
Never>`) publishes `idle`, `recording(language, since:)` and
`transcribing(language, since:)`. `DictationDisplay.elapsed(since:now:)`
formats the elapsed time.

## Quit, crash and Turn off

FreeDesk holds `mic-mute.lock` while it runs. Quitting FreeDesk (Quit,
`launchctl kickstart -k`, `freedesk-off`) puts a pending clipboard back and
unmutes every device. Values that cannot be put back stay in
`mic-mute.json`:

- after a crash, the next start (launchd starts FreeDesk again) restores
  them;
- `freedesk-off` runs `FreeDeskDockGuard restore-mic` after FreeDesk has
  stopped. Devices that are not connected are named in its output, and
  `FreeDeskDockGuard restore-mic --follow` keeps running: it restores each
  device when it connects, and ends when nothing is left or when FreeDesk
  runs again (log: `~/Library/Logs/FreeDesk/freedesk-mic.log`).
  `freedesk-off --restore-mic` runs only this step.

## Mock

`FREEDESK_MOCK=1` uses synthetic devices and registers no keys.
`FREEDESK_MOCK_CONTROLS=<muted|recording-pt|recording-en|transcribing|secure>`
picks a state for screenshots.
