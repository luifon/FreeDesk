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

## Panel (340 × 210 points minimum)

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

## Liked Songs

Click the **outline heart** beside Repeat to add the current song. FreeDesk
checks the track in Spotify again before sending the add request. A
**filled green heart** means Spotify confirmed the song is saved and is
a status indicator. The panel checks when it opens, when the track changes,
and about once a minute while it stays open.
Hover over the icon to check its status. After a failed check or an
unconfirmed save, click the retry arrow to check again. You can add Spotify catalog songs while playing or paused.

To connect, reuse a compatible Spotify app registration or create a Personal
app in the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard).
The registration needs Web API access for `user-library-read` and
`user-library-modify` and must list `dev.freedesk.spotify://callback` as a
Redirect URI. The app owner needs Spotify Premium. If you use an account
other than the app owner’s, add it in the app’s User Management. In the
FreeDesk Spotify panel, click the link icon beside Repeat, paste the app’s public
Client ID, and approve library access for the same account you use in the
Spotify desktop app. That browser account determines which Liked Songs
library FreeDesk checks and updates. [Spotify access tiers](https://developer.spotify.com/personal/documentation/web-api/concepts/access-tiers)

FreeDesk remembers the public Client ID. By default, the Spotify login lasts
until FreeDesk quits. Select **Remember this Spotify login on this Mac**
during setup to keep the refresh token in the Mac’s local Keychain. FreeDesk
keeps the access token in memory in either mode. Right-click the heart and choose **Disconnect** to clear
FreeDesk’s login and remove its saved Keychain entry, then connect again to
switch accounts. To revoke FreeDesk’s access at Spotify, remove the app from
your [Spotify account’s app permissions](https://www.spotify.com/account/apps/).

Disconnect turns off automatic login restoration before FreeDesk tries to
remove the saved entry. If cleanup fails, choose **Retry cleanup**. If
FreeDesk couldn’t restore a saved login, choose **Retry Keychain** to try
reading it again.

If FreeDesk asks you to connect again, authorize the Spotify account you use
on this Mac. If the panel says to check Spotify User Management, confirm
that account is listed in the app’s Developer Dashboard before retrying.
[Spotify User Management](https://developer.spotify.com/personal/documentation/web-api/concepts/user-management)

The feature uses the [Spotify PKCE authorization flow](https://developer.spotify.com/personal/documentation/web-api/concepts/authorization-code-pkce-flow),
[Check User’s Saved Items](https://developer.spotify.com/personal/documentation/web-api/reference/check-library-contains)
and [Save Items to Library](https://developer.spotify.com/personal/documentation/web-api/reference/save-library-items).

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

## Lyrics

The open panel always shows the lyrics of a track that has timed lyrics.
One switch, "Lyrics on the Dock tile", controls only the closed tile. It is
off by default and is stored in `config.json` as
`widgets.spotify.showLyrics`. The switch is at the bottom of the panel, in
the tile's right-click menu (above the app's items) and in Settings ›
Widgets › Spotify.

When Spotify has a track with timed lyrics:

- With the switch on, the tile shows the line sung now (bright; gray while Spotify is paused)
  and the next line (dim, smaller), with the position bar kept. A line
  without text (a pause in the singing) and the time before the first line
  show `♪`.
- The panel (whatever the switch says) keeps its top part (cover, track, position bar with times,
  buttons) and adds a 150-point lyrics area below the buttons. The area
  scrolls by itself (0.35 seconds per line change): the line sung now is
  white, larger and in the vertical middle; earlier and later lines are dim.

When the track has no timed lyrics, nothing plays, or the lookup failed,
the tile shows the track as with the switch off. The panel then shows a
one-line note in place of the lyrics area: `Looking up timed lyrics…`,
`No timed lyrics for this song`, or `Lyrics lookup failed: <reason> ·
retry in <time>`. With the switch off, the tile is as described above.

### Timing

The line follows Spotify's position, read by the scripts above and moved
forward between reads by the time passed while Spotify plays. A timer
fires at each line change, so a line changes on time without a read.
While the tile shows lyrics, Spotify plays and the panel is closed,
FreeDesk reads Spotify every 4 seconds, so a seek done in Spotify moves the
lyrics (Spotify's playback notification covers play, pause and a track
change only). The open panel reads every second. While Spotify is paused,
the position does not move and the lines stay.

### Source: LRCLIB

Timed lyrics come from LRCLIB (`https://lrclib.net`), with one request per
new track:

```
GET https://lrclib.net/api/get?track_name=…&artist_name=…&album_name=…&duration=<seconds>
User-Agent: FreeDesk/<version> (https://github.com/luifon/FreeDesk)
```

The request carries only the four track fields and the User-Agent (no
cookies, no personal data). It runs in a background task with a
10-second request timeout and a 20-second total timeout. The
`syncedLyrics` field of the answer is LRC text; a 404, an answer with only
plain lyrics, or an instrumental track counts as "no timed lyrics".
Lyrics are looked up only while the panel is open or the tile switch is
on; a running request is cancelled when the panel closes with the switch
off, or when the track changes. Reopening the panel reads the cache, so it
sends no new request for the same track. A failed lookup (no
connection, a timeout, an HTTP error) is not cached and is tried again
after 30 seconds, then after a wait that doubles each time, up to 10
minutes.

The LRC reader supports `[mm:ss]`, `[mm:ss.x]` to `[mm:ss.xxx]` and
`[mm:ss:xx]` time tags, several time tags before one text, `[offset:±ms]`
(a positive offset shows lines earlier), word time tags `<mm:ss.xx>`
(removed) and ID tags such as `[ar:]` and `[ti:]` (ignored).

### Cache

Answers are cached in `~/Library/Application Support/FreeDesk/lyrics-cache/`,
one JSON file per track (`<SHA-256 of the track fields>.json`, format
`freedesk.lyrics/1`), so each track is requested once. A "no timed lyrics"
answer expires after 7 days, because LRCLIB adds entries over time. The
folder holds at most 1000 files and 10 MB: after a write over a limit, the
least recently used files are deleted until it is at 90 % of each limit.
Deleting the folder is safe; FreeDesk asks LRCLIB again.

## Files

`spotify.json` in FreeDesk's support folder holds the last track (name,
artist, album, length, cover URL, URI, position) so the tile can show it
while Spotify does not run. It is written when the track or the play state
changes. A file that cannot be read counts as no last track.

## Synthetic data

`FREEDESK_MOCK=1` sends no Apple events and shows synthetic tracks.
`FREEDESK_MOCK_SPOTIFY=<playing|paused|stopped|closed|starting|waiting|denied|noanswer|notinstalled>`
picks the state (default `playing`); the buttons change the synthetic
state. Clicking the outline heart saves the synthetic song in memory.
The filled heart shows that the song is saved.
`FREEDESK_MOCK_LYRICS=<timed|none|failed|loading>` turns the tile
switch on with invented lines (`timed`) or the given state; no request is sent,
and the switch changes only the running app, not `config.json`.
