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
| speaker | none | the sound output (the panel lists the devices) |
| `pt`, `en` | red fill | recording in that language |
| `pt`, `en` | amber fill | that recording is being transcribed |
| `pt`, `en` | amber border | macOS Secure Input stops that language's key (see below) |

A click opens the panel. The tool tip lists the microphone state, the sound
output and the dictation state.

## Panel

- **Microphone (every app)**: On / Muted. Mute sets
  `kAudioDevicePropertyMute` on the input scope of every input device. A
  device without a mute control gets input volume 0. Devices that connect
  while muted are muted too, and an input that another app turns up again
  is muted again. Unmute puts back each device's earlier values. A device
  that is not connected at unmute time gets its values back when it
  connects.
- **Sound output**: the devices that macOS's Sound settings offer as
  outputs, the current one marked "✓ in use". **Use** makes a device the
  default output. The alert-sound device moves with it only when it was the
  same device as the earlier default output.
- **Dictation**: the keys, the `pt` and `en` buttons, the recording state
  with the elapsed time, the last result, and which path receives the keys.
  The buttons close the panel first, so the app that had focus gets the
  text.

## Dictation

The keys are `dictation.pt` and `dictation.en` (Settings › Dictation;
defaults ⌥Space and ⌥⇧Space). The command is `dictation.command` in
`config.json` (an empty list turns dictation off).

1. A dictation key or button runs `<command> start`. The key sets the
   language.
2. Either key runs `<command> stop <lang>` with the language of the key that
   started the recording. Key presses are ignored until the command ends.
3. FreeDesk puts the command's standard output on the clipboard (trailing
   white space removed), posts ⌘V to the focused app, and puts the earlier
   clipboard contents back 0.4 s later. When the clipboard changed in those
   0.4 s, the newer contents are kept. Empty output shows "No speech
   detected".

Time limits: 15 s for `start`, 600 s for `stop` (transcription).

The command is a program and its arguments, never a shell line; `~/` is
expanded, and a plain name is looked up in `PATH`, `~/.local/bin`,
`/opt/homebrew/bin` and `/usr/local/bin`. The recorder runs as FreeDesk's
child, so macOS asks for the **Microphone** permission for FreeDesk before
the first recording. Pasting needs **Accessibility**; without it the text
stays on the clipboard.

If FreeDesk quits during a recording, it runs `<command> stop <lang>` in its
own session so the recorder does not keep running; the text is not pasted.

### How FreeDesk receives the keys

1. Each key is registered with Carbon's `RegisterEventHotKey` (no
   permission). macOS 27.2 accepts ⌥Space and ⌥⇧Space.
2. When macOS refuses a key (macOS 15 and later can refuse keys whose only
   modifiers are Option and Shift), FreeDesk reads it with a `CGEventTap`
   that removes the key's events, so the focused app does not also get them.
   This needs Accessibility.

The log (`dictation: pt key ⌥Space via hotkey`) and the panel ("Keys: Carbon
hotkeys" or "Keys: event tap") say which path is active.
`FREEDESK_DICTATION_KEYS=tap` uses the event tap for both keys.

### Secure Input

While an app holds macOS Secure Input (a password field, some terminals),
event taps of other apps receive no key events. Checked on macOS 27.2: a
key on the event tap did nothing, and the same key as a Carbon hotkey still
started a recording. For a key on the event tap without ⌘ or ⌃, the tile
draws an amber border on its language and the panel says "Secure Input on
(held by <app>): ⌥Space paused". The `pt` and `en` buttons still work.

## Recording state for the notch

`ControlsCenter.shared.phase` (a Combine `CurrentValueSubject<DictationPhase,
Never>`) publishes `idle`, `recording(language, since:)` and
`transcribing(language, since:)`. `DictationDisplay.elapsed(since:now:)`
formats the elapsed time.

## Quit and crash

Quitting FreeDesk (Quit, `launchctl kickstart -k`, `freedesk-off`) unmutes
every device. Before it mutes, FreeDesk writes the earlier values to
`mic-mute.json` in its support folder; after a crash, the next start (launchd
starts FreeDesk again) restores them and deletes the file.

## Mock

`FREEDESK_MOCK=1` uses synthetic devices and registers no keys.
`FREEDESK_MOCK_CONTROLS=<muted|recording-pt|recording-en|transcribing|secure>`
picks a state for screenshots.
