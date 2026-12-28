# Controls widget (`controls`)

Add `controls` to a workspace’s Dock items to show the audio controls tile.
FreeDesk starts the widget at launch. Microphone mute applies to every app
across workspaces.

## Tile

A 52-point tile with two cells. A click opens the panel. The tooltip lists
the microphone state and current sound output.

| Cell | Color | Meaning |
|---|---|---|
| microphone | red fill | every input device is muted by FreeDesk |
| microphone | amber fill | the mute is on but an input still passes sound; or a device keeps FreeDesk's mute until it is connected again; or `mic-mute.json` cannot be written |
| speaker | none | the sound output (the panel lists the devices) |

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

## Quit, crash and Turn off

FreeDesk holds `mic-mute.lock` while it runs. Quitting FreeDesk (Quit,
`launchctl kickstart -k`, `freedesk-off`) restores FreeDesk-managed microphone settings.
Values that cannot be put back stay in `mic-mute.json`:

- after a crash, the next start (launchd starts FreeDesk again) restores
  them;
- `freedesk-off` runs `FreeDeskDockGuard restore-mic` after FreeDesk has
  stopped. Devices that are not connected are named in its output, and
  `FreeDeskDockGuard restore-mic --follow` keeps running: it restores each
  device when it connects, and ends when nothing is left or when FreeDesk
  runs again (log: `~/Library/Logs/FreeDesk/freedesk-mic.log`).
  `freedesk-off --restore-mic` runs only this step.

## Mock

`FREEDESK_MOCK=1` uses synthetic devices. Set `FREEDESK_MOCK_CONTROLS=muted`
to show the muted state.
