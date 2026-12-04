# Spotify widget (`spotify`)

A built-in widget that shows and controls the Spotify app. It is usually
shown in place of Spotify's Dock icon:

```json
"dock": { "appWidgets": { "com.spotify.client": "spotify" } }
```

Settings › Dock › Apps shown as a widget and Settings › Widgets › Spotify
edit this entry. Without it, Spotify keeps its normal icon. Add
`{ "app": "com.spotify.client" }` to a workspace's `items` to keep the tile in the Dock
while Spotify does not run.

## Permission

FreeDesk controls Spotify through Spotify's AppleScript dictionary, which
needs the macOS Automation permission (System Settings › Privacy &
Security › Automation › FreeDesk › Spotify). FreeDesk asks for it the first
time the tile is shown while Spotify runs; macOS shows its prompt once.
Until the user answers, the tile says `waiting for Spotify…`; when the
permission is denied, it says `needs Automation` in amber and the panel
says where to allow it. The Permissions tab in Settings shows the state.

## Tile (132 points)

| State | First line | Second line |
|---|---|---|
| Playing | `♫ SPOTIFY` | `❚❚ Track · Artist` |
| Paused | `♫ SPOTIFY` | `▶ Track · Artist` (faint) |
| Spotify runs, nothing played yet | `♫ SPOTIFY` | `▶ nothing playing` (faint) |
| Spotify does not run | `♫ SPOTIFY · CLOSED` | `▶` and the last track FreeDesk saw (faint) |
| Play pressed while Spotify did not run | `♫ SPOTIFY · STARTING` | the last track (faint) |
| Waiting for Spotify or for the permission answer | `♫ SPOTIFY` | `waiting for Spotify…` |
| Automation denied | `♫ SPOTIFY` | `needs Automation` (amber) |
| Spotify did not answer within 3 seconds | `♫ SPOTIFY` | `no answer` (red) |
| Not installed | `♫ SPOTIFY` | `not installed` |

The glyphs are the approved mock's: `❚❚` while Spotify plays, `▶` while it
does not. The gray dot under the tile shows that Spotify runs, as for app
icons.

## Clicks

- A click opens the panel at once; a click on the open tile closes it.
- A double click (second click within the macOS double-click interval,
  measured between the two mouse events' own times) closes the panel and
  brings Spotify forward, or starts it.
- Hover shows Spotify's window previews and a right click its app menu,
  as for app icons.

## Panel (340 × 210 points)

The cover (loaded from Spotify's `artwork url`), the track name, artist
and album; the position bar with the elapsed time and the length; the
buttons shuffle, previous, play / pause, next and repeat. Shuffle and
repeat are amber while they are on. A click on the position bar moves to
that point of the track.

While Spotify does not run, the panel shows the last track and only Play
is enabled. Play starts Spotify (without bringing it forward), waits until
Spotify answers, and sends `play`; when Spotify has nothing queued after
the start, it plays the last track by its `spotify:` URI. FreeDesk stops
waiting after 20 seconds, also when a read is still waiting for Spotify or
for the Automation prompt.

## Reads

Scripts run on a background queue, one at a time, each with a 3-second
AppleScript timeout, so a Spotify that does not answer cannot block the
Dock. Every script first checks that Spotify runs, because a script that
talks to an app that does not run starts it.

The state is read again on Spotify's distributed notification
`com.spotify.client.PlaybackStateChanged`, when Spotify starts or quits,
and after each button. While the panel is open it is read every second;
after a read that failed (no answer, an error) the panel reads again after
2, 4, 8 and then every 16 seconds, so it recovers without a playback
notification. While the permission is denied, FreeDesk checks again every
3 seconds with the panel open and each time another app becomes active (for
example when you come back from System Settings); a denied Apple event
returns at once and shows no prompt. Nothing is read while no Dock shows
the tile.

A cover that cannot be loaded is tried again after 5 seconds, then after a
wait that doubles each time, up to 10 minutes.

## Files

`spotify.json` in FreeDesk's support folder holds the last track (name,
artist, album, length, cover URL, URI, position) so the tile can show it
while Spotify does not run. It is written when the track or the play state
changes. A file that cannot be read counts as no last track.

## Synthetic data

`FREEDESK_MOCK=1` sends no Apple events and shows synthetic tracks.
`FREEDESK_MOCK_SPOTIFY=<playing|paused|stopped|closed|starting|waiting|denied|noanswer|notinstalled>`
picks the state (default `playing`); the buttons change the synthetic
state.
