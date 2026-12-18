.pragma library

// Pure helpers for the Navidrome bar plugin. No QML types here, so
// test/run.js can load this file in Node and check it.

var MAX_STR = 300

function str(v, limit) {
  if (v === undefined || v === null) return ""
  var t = String(v).replace(/[\u0000-\u001f\u007f]/g, " ")
  return t.length > (limit || MAX_STR) ? t.slice(0, limit || MAX_STR) : t
}

// For sinks whose text format the plugin does not control (notifications).
function plain(v, limit) {
  return str(v, limit).replace(/[<>&]/g, "")
}

function validId(v) {
  return typeof v === "string" && /^[A-Za-z0-9_.:-]{1,128}$/.test(v)
}

function emptyPlayer() {
  return { playing: false, paused: true, index: -1, count: 0, position: 0, duration: 0,
           volume: 80, repeat: "off", song: null, queueRev: 0 }
}

function emptySession() {
  return { state: "starting", server: "", user: "", error: "" }
}

function num(v, fallback, lo, hi) {
  var n = Number(v)
  if (!isFinite(n)) return fallback
  return Math.max(lo, Math.min(hi, n))
}

// Re-check a song object before it is shown or sent back.
function song(d) {
  if (!d || typeof d !== "object" || !validId(d.id)) return null
  return {
    id: d.id,
    title: str(d.title) || "?",
    artist: str(d.artist),
    artistId: validId(d.artistId) ? d.artistId : "",
    album: str(d.album),
    albumId: validId(d.albumId) ? d.albumId : "",
    coverArt: validId(d.coverArt) ? d.coverArt : "",
    duration: num(d.duration, 0, 0, 1e6),
    track: num(d.track, 0, 0, 10000),
    disc: num(d.disc, 0, 0, 1000),
    year: num(d.year, 0, 0, 9999),
    starred: d.starred === true,
    format: str(d.format, 20)
  }
}

function parsePlayer(d) {
  var p = emptyPlayer()
  if (!d || typeof d !== "object") return p
  p.playing = d.playing === true
  p.paused = d.paused !== false
  p.index = Math.round(num(d.index, -1, -1, 100000))
  p.count = Math.round(num(d.count, 0, 0, 100000))
  p.position = num(d.position, 0, 0, 1e7)
  p.duration = num(d.duration, 0, 0, 1e7)
  p.volume = Math.round(num(d.volume, 80, 0, 130))
  p.repeat = d.repeat === "all" || d.repeat === "one" ? d.repeat : "off"
  p.song = song(d.song)
  p.queueRev = Math.round(num(d.queueRev, 0, 0, 1e12))
  return p
}

function parseSession(d) {
  var states = ["starting", "loggedOut", "connecting", "ready", "error"]
  if (!d || typeof d !== "object") return emptySession()
  return {
    state: states.indexOf(d.state) >= 0 ? d.state : "error",
    server: str(d.server, 500),
    user: str(d.user, 200),
    error: str(d.error, 40)
  }
}

// 75 -> "1:15", 3725 -> "1:02:05"
function time(sec) {
  var t = Math.max(0, Math.floor(Number(sec) || 0))
  var h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), s = t % 60
  var ss = s < 10 ? "0" + s : String(s)
  if (h > 0) return h + ":" + (m < 10 ? "0" + m : m) + ":" + ss
  return m + ":" + ss
}

function truncate(text, max) {
  var t = str(text)
  if (max <= 1 || t.length <= max) return t
  return t.slice(0, max - 1).replace(/\s+$/, "") + "…"
}

// Bar label for the playing song, by setting.
function barLabel(mode, song, max) {
  if (!song || mode === "none") return ""
  if (mode === "artistTitle" && song.artist) return truncate(song.artist + " – " + song.title, max)
  return truncate(song.title, max)
}

// Flatten a library answer into rows for the one list view.
// kinds: header, song, album, artist, playlist, empty
function rows(view, data) {
  var out = []
  if (!data) return out
  function add(kind, items, extra) {
    for (var i = 0; i < (items || []).length; i++) {
      var r = { kind: kind, item: items[i] }
      if (extra) for (var k in extra) r[k] = extra[k]
      out.push(r)
    }
  }
  if (view === "search") {
    if (data.artists && data.artists.length) { out.push({ kind: "header", label: "search.artists" }); add("artist", data.artists) }
    if (data.albums && data.albums.length) { out.push({ kind: "header", label: "search.albums" }); add("album", data.albums) }
    if (data.songs && data.songs.length) { out.push({ kind: "header", label: "search.songs" }); add("song", data.songs.map(song).filter(Boolean)) }
  } else if (view === "starred") {
    if (data.songs && data.songs.length) { out.push({ kind: "header", label: "search.songs", count: data.songs.length }); add("song", data.songs.map(song).filter(Boolean)) }
    if (data.albums && data.albums.length) { out.push({ kind: "header", label: "search.albums", count: data.albums.length }); add("album", data.albums) }
    if (data.artists && data.artists.length) { out.push({ kind: "header", label: "search.artists", count: data.artists.length }); add("artist", data.artists) }
  } else if (view === "home" || view === "artist") {
    add("album", data.albums)
  } else if (view === "artists") {
    add("artist", data.artists)
  } else if (view === "playlists") {
    add("playlist", data.playlists)
  } else if (view === "album" || view === "playlist" || view === "queue") {
    add("song", (data.songs || []).map(song).filter(Boolean))
  }
  for (var j = 0; j < out.length; j++) out[j].row = j
  return out
}

// The songs of a row list, and where `row` sits among them.
function songsOf(list, row) {
  var songs = [], start = 0
  for (var i = 0; i < list.length; i++) {
    if (list[i].kind !== "song") continue
    if (i === row) start = songs.length
    songs.push(list[i].item)
  }
  return { songs: songs, start: start }
}

// Next selectable row from `from` moving by `dy`, skipping headers.
function moveCursor(list, from, dy) {
  if (!list.length) return -1
  var i = from < 0 ? (dy > 0 ? -1 : list.length) : from
  for (var n = 0; n < list.length; n++) {
    i += dy > 0 ? 1 : -1
    if (i < 0 || i >= list.length) return from
    if (list[i].kind !== "header") return i
  }
  return from
}

// Filter artists locally (the list is loaded once).
function filterArtists(list, query) {
  var q = str(query).trim().toLowerCase()
  if (!q) return list
  return list.filter(function(a) { return a.name.toLowerCase().indexOf(q) >= 0 })
}

function errorKey(code) {
  var known = ["auth", "network", "http", "badUrl", "noKeyring", "noMpv", "server", "badResponse", "tooBig",
               "missing", "loggedOut", "noRadio", "empty", "streamFailed", "noPassword", "helperDied", "busy"]
  return "error." + (known.indexOf(code) >= 0 ? code : "generic")
}

if (typeof module !== "undefined") module.exports = {
  str: str, plain: plain, validId: validId, emptyPlayer: emptyPlayer, emptySession: emptySession, song: song,
  parsePlayer: parsePlayer, parseSession: parseSession, time: time, truncate: truncate, barLabel: barLabel,
  rows: rows, songsOf: songsOf, moveCursor: moveCursor, filterArtists: filterArtists, errorKey: errorKey
}
