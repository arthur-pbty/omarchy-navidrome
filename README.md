# Navidrome Player for Omarchy

Play your [Navidrome](https://www.navidrome.org) library from the Omarchy bar.
Works with any Subsonic-API server (Navidrome, Gonic, Airsonic, Ampache…).

![Navidrome card](preview.png)

## Features

- **Now playing in the bar**: the song title (or artist – title), accent colored
  while it plays. Right click play/pause, middle click next, scroll for volume.
- **Player card** on left click: cover, artist and album (click them to open),
  format pill (`FLAC`, `MP3 320`…), seek bar, shuffle, previous, play/pause,
  next, repeat (off / all / one), volume.
- **Library**: new, recent, most played and random albums; every artist (filter
  as you type); playlists; favourites; the queue.
- **Search** artists, albums and songs as you type.
- **Favourites**: heart any song, album or artist; shuffle all your favourites.
- **Random mix** of the whole library, **shuffle** an album, a playlist or an
  artist's whole discography, **radio** from a song or an artist (similar songs,
  when your server has Last.fm or ListenBrainz data; falls back to top songs).
- **Queue**: add songs (hover, middle click or Shift+Enter), jump, remove,
  shuffle what's next, clear.
- **Scrobbling**: Navidrome gets "now playing" and the play once you have heard
  half the song (or 4 minutes), so its stats, "recently played" and your
  Last.fm / ListenBrainz scrobbling work.
- **Media keys**: playback runs in `mpv` with `mpv-mpris`, so the keyboard's
  media keys, `playerctl` and Omarchy's media widget control it.
- **Keeps playing across shell reloads**, and remembers the queue: press play
  after a reboot and it picks up where you stopped.
- **Keyboard driven**: `/` search, `j`/`k` or arrows to move, `Enter` to open or
  play, `Shift+Enter` to queue, `Space` play/pause, `n`/`p` next/previous,
  `f` heart the playing song, `s` shuffle, `+`/`-` volume, `←`/`→` tabs,
  `Esc` back.
- English and French.

## Why another one

It is built to never freeze the bar and never lose a click. One small helper
process (Python standard library only) starts with the shell and does all the
work: it keeps the Subsonic session, talks to a single `mpv` over its socket
and fetches covers on its own workers. The bar only sends it one line of JSON
per action, so nothing waits on the network, and a command sent while another
runs is queued, not dropped. With several monitors, every bar shares the same
helper and the same queue.

## Requirements

- `mpv` and `python3` (standard on Omarchy).
- `mpv-mpris` (Arch package of the same name) for media keys, optional.
- A Secret Service keyring for the password (`secret-tool`, GNOME Keyring),
  standard on Omarchy.

## Install

From the marketplace, or with:

```sh
omarchy plugin add https://github.com/arthur-pbty/omarchy-navidrome --enable
```

Click the music note in the bar and sign in with your server address, username
and password.

## Settings

`omarchy bar set arthur-pbty.navidrome <key> <value>`:

| Key | Values | Default |
| --- | --- | --- |
| `barLabel` | `none`, `title`, `artistTitle` | `title` |
| `labelMaxChars` | 8 – 80 | 28 |
| `hideWhenIdle` | `On`, `Off` | `Off` |
| `trackNotifications` | `On`, `Off`: a notification on each new song while the card is closed | `Off` |

## Shortcuts

The widget answers `omarchy-shell arthur-pbty.navidrome <method>` with
`toggle`, `next`, `previous`, `random`, `star`, `open`, `close` and `status`.
For example, in `~/.config/hypr/bindings.conf`:

```
bindd = SUPER ALT, M, Navidrome, exec, omarchy-shell arthur-pbty.navidrome open
bindd = SUPER ALT, R, Random mix, exec, omarchy-shell arthur-pbty.navidrome random
```

## Privacy and security

- The password is stored in your desktop keyring, handed to the helper on
  stdin, never written to a file or put on a command line. Server address and
  username are in `~/.config/omarchy/navidrome/config.json` (mode 600).
- Requests use Subsonic token authentication (a salted hash, new salt each
  time). Stream URLs carry that token, so they go to `mpv` over its private
  socket in `$XDG_RUNTIME_DIR` and are never written to disk; the saved queue
  (`~/.local/state/omarchy-navidrome/queue.json`, mode 600) holds song ids and titles, no token.
- Everything the server sends is size-limited and validated, and shown as
  plain text. Covers are cached in `~/.cache/omarchy-navidrome` (200 MB max).
- The plugin only talks to the server you sign in to. Use an `https://`
  address unless the server is on your own network.

## Remove

```sh
omarchy plugin remove arthur-pbty.navidrome
```

Sign out first (the icon next to *Random mix*) to remove the password from
the keyring.

## Development

```sh
node test/run.js
omarchy agent look plugin .
```

## License

MIT
