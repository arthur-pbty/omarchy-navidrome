// node test/run.js — checks for Nav.js (loaded without its QML pragma)
// and for the helper's protocol, run with python3 against no server.
const fs = require("fs"), path = require("path"), assert = require("assert")
const src = fs.readFileSync(path.join(__dirname, "..", "Nav.js"), "utf8").replace(/^\.pragma library/m, "")
const m = { exports: {} }; new Function("module", src)(m); const Nav = m.exports

// Time
assert.strictEqual(Nav.time(0), "0:00")
assert.strictEqual(Nav.time(75), "1:15")
assert.strictEqual(Nav.time(3725), "1:02:05")
assert.strictEqual(Nav.time(-4), "0:00")
assert.strictEqual(Nav.time("x"), "0:00")

// Hostile song data: ids, markup, control characters, sizes
const evil = Nav.song({ id: "../../etc/passwd", title: "x" })
assert.strictEqual(evil, null, "path-like id refused")
const s = Nav.song({ id: "abc_DEF-1", title: "<img src=https://example.invalid/t>" + "a".repeat(1000),
                     artist: "A\u0000\nB", duration: "1e99", starred: "yes", coverArt: "$(rm -rf ~)" })
assert.ok(s.title.length <= 300)
assert.strictEqual(s.artist, "A  B")
assert.strictEqual(s.duration, 1e6)
assert.strictEqual(s.starred, false, "only boolean true counts")
assert.strictEqual(s.coverArt, "", "bad cover id dropped")
assert.strictEqual(Nav.plain("<b>hi</b> & co"), "bhi/b  co")

// Player / session parsing
const p = Nav.parsePlayer({ playing: true, paused: false, index: "3", volume: 999, repeat: "loop", song: { id: "1", title: "t" } })
assert.strictEqual(p.playing, true)
assert.strictEqual(p.index, 3)
assert.strictEqual(p.volume, 130)
assert.strictEqual(p.repeat, "off")
assert.strictEqual(p.song.id, "1")
assert.strictEqual(Nav.parsePlayer(null).song, null)
assert.strictEqual(Nav.parseSession({ state: "pwned" }).state, "error")
assert.strictEqual(Nav.parseSession({ state: "ready", server: "https://x" }).state, "ready")

// Bar label
const song = { title: "Around the World", artist: "Daft Punk" }
assert.strictEqual(Nav.barLabel("none", song, 28), "")
assert.strictEqual(Nav.barLabel("title", song, 28), "Around the World")
assert.strictEqual(Nav.barLabel("artistTitle", song, 28), "Daft Punk – Around the World")
assert.strictEqual(Nav.barLabel("artistTitle", song, 12), "Daft Punk –…")
assert.strictEqual(Nav.barLabel("title", null, 28), "")

// Rows, songs and cursor
const search = { artists: [{ id: "a1", name: "Daft Punk" }], albums: [], songs: [{ id: "s1", title: "One" }, { id: "s2", title: "Two" }, { id: "bad/id" }] }
const rows = Nav.rows("search", search)
assert.deepStrictEqual(rows.map(r => r.kind), ["header", "artist", "header", "song", "song"])
const pick = Nav.songsOf(rows, 4)
assert.strictEqual(pick.songs.length, 2)
assert.strictEqual(pick.start, 1)
assert.strictEqual(Nav.moveCursor(rows, -1, 1), 1, "skips the header")
assert.strictEqual(Nav.moveCursor(rows, 1, 1), 3, "skips the next header")
assert.strictEqual(Nav.moveCursor(rows, 4, 1), 4, "stays at the end")
assert.strictEqual(Nav.moveCursor(rows, 1, -1), 1, "stays at the start")
assert.strictEqual(Nav.moveCursor([], -1, 1), -1)
assert.strictEqual(Nav.rows("album", { songs: [{ id: "x" }] })[0].kind, "song")
assert.strictEqual(Nav.rows("playlists", { playlists: [{ id: "p" }] })[0].kind, "playlist")
assert.deepStrictEqual(Nav.filterArtists([{ name: "Daft Punk" }, { name: "Muse" }], "PUNK").map(a => a.name), ["Daft Punk"])

// Error keys never come from the server verbatim
assert.strictEqual(Nav.errorKey("auth"), "error.auth")
assert.strictEqual(Nav.errorKey("<script>"), "error.generic")

// Every key used by the UI exists in English, and French has the same keys.
const en = JSON.parse(fs.readFileSync(path.join(__dirname, "..", "i18n", "en.json"), "utf8"))
const fr = JSON.parse(fs.readFileSync(path.join(__dirname, "..", "i18n", "fr.json"), "utf8"))
assert.deepStrictEqual(Object.keys(fr).sort(), Object.keys(en).sort(), "fr.json and en.json have the same keys")
const qml = fs.readFileSync(path.join(__dirname, "..", "BarWidget.qml"), "utf8")
for (const mt of qml.matchAll(/strings\.tn?\("([a-zA-Z.]+)"/g)) if (!mt[1].endsWith(".")) assert.ok(mt[1] in en, "missing key " + mt[1])
for (const k of ["home", "artists", "playlists", "starred", "queue", "search", "album", "artist", "playlist"])
  assert.ok(("empty." + k) in en, "missing empty." + k)
for (const code of ["auth", "network", "streamFailed", "helperDied", "noRadio"]) assert.ok(Nav.errorKey(code) in en)

// Every Text in the QML is plain text (no rich-text sink for server data).
const texts = qml.match(/\bText \{/g) || []
const plainTexts = qml.match(/Text \{\s*\n(?:[^\n]*\n){0,6}?\s*textFormat: Text\.PlainText/g) || []
assert.strictEqual(plainTexts.length, texts.length, "every Text sets textFormat: Text.PlainText")

// The helper: protocol checks that need no server.
const { spawnSync } = require("child_process")
const os = require("os")
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "navidrome-test-"))
const env = Object.assign({}, process.env, {
  XDG_CONFIG_HOME: path.join(tmp, "config"), XDG_STATE_HOME: path.join(tmp, "state"),
  XDG_CACHE_HOME: path.join(tmp, "cache"), XDG_RUNTIME_DIR: tmp
})
const input = [
  "not json",
  JSON.stringify({ id: 1, cmd: "session" }),
  JSON.stringify({ id: 2, cmd: "nope" }),
  JSON.stringify({ id: 3, cmd: "album", albumId: "../../x" }),
  JSON.stringify({ id: 4, cmd: "search", query: "x" }),
  JSON.stringify({ id: 5, cmd: "login", server: "file:///etc/passwd", user: "u", password: "p" }),
  JSON.stringify({ id: 6, cmd: "login", server: "https://user:pw@example.invalid", user: "u", password: "p" }),
  JSON.stringify({ id: 7, cmd: "cover", coverId: "a b" }),
  ""
].join("\n")
// Keep stdin open a moment: at end of input the helper exits at once, as it does when the shell reloads.
const r = spawnSync("bash", ["-c", '(cat; sleep 3) | python3 -I "$0"', path.join(__dirname, "..", "bin", "navidrome-daemon")],
                    { input, env, timeout: 20000 })
const out = r.stdout.toString().trim().split("\n").map(l => JSON.parse(l))
const reply = id => out.find(o => o.type === "reply" && o.id === id)
assert.ok(out.some(o => o.type === "session" && o.state === "loggedOut"), "starts logged out with no config")
assert.strictEqual(reply(2).error, "unknownCommand")
assert.strictEqual(reply(3).error, "badId")
assert.strictEqual(reply(4).error, "loggedOut")
assert.strictEqual(reply(5).error, "badUrl")
assert.strictEqual(reply(6).error, "badUrl")
assert.strictEqual(reply(7).error, "badId")
fs.rmSync(tmp, { recursive: true, force: true })

// Network deadline, cache limit and bounded queues.
const h = spawnSync("python3", ["-I", path.join(__dirname, "test_helper.py")], { timeout: 60000 })
assert.strictEqual(h.status, 0, h.stderr.toString())

console.log("ok")
