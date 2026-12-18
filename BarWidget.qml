import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Nav.js" as Nav

// Navidrome in the bar. All the work happens in bin/navidrome-daemon, one
// long-running helper started with the shell: it holds the Subsonic session,
// drives a detached mpv over its socket and scrobbles. This file only sends
// it JSON lines and draws what it answers, so a click is never lost and the
// shell never waits on the network.
BarWidget {
  id: root
  moduleName: "arthur-pbty.navidrome"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------------------------------------------------------------- settings
  readonly property string labelMode: {
    var m = String(setting("barLabel", "title"))
    return ["none", "title", "artistTitle"].indexOf(m) >= 0 ? m : "title"
  }
  readonly property int labelMax: Math.round(Nav.num(setting("labelMaxChars", 28), 28, 8, 80))
  readonly property bool hideWhenIdle: setting("hideWhenIdle", "Off") === "On"
  readonly property bool notifyTrack: setting("trackNotifications", "Off") === "On"
  function script(name) { return Qt.resolvedUrl("bin/" + name).toString().replace(/^file:\/\//, "") }

  // ---------------------------------------------------------------- helper process
  property var session: Nav.emptySession()
  property var player: Nav.emptyPlayer()
  property int nextId: 1
  property var callbacks: ({})
  property var outbox: []
  property int restarts: 0
  property string helperError: ""
  property string notice: ""
  readonly property bool ready: session.state === "ready"
  readonly property var song: player.song

  function send(cmd, args, cb) {
    var msg = args ? JSON.parse(JSON.stringify(args)) : {}
    msg.cmd = cmd
    msg.id = nextId++
    if (cb) callbacks[msg.id] = cb
    var line = JSON.stringify(msg) + "\n"
    if (helper.running) helper.write(line)
    else outbox.push(line)          // sent as soon as the helper is up
    return msg.id
  }

  function onLine(line) {
    var m
    try { m = JSON.parse(line) } catch (e) { return }
    if (!m || typeof m !== "object") return
    if (m.type === "state") {
      var prevId = song ? song.id : ""
      var p = Nav.parsePlayer(m)
      // The helper's echo of an older volume must not undo quick key presses.
      if (Date.now() - volumeTouched < 500) p.volume = player.volume
      player = p
      if (player.song && player.song.id !== prevId) onTrackChanged()
    } else if (m.type === "session") {
      session = Nav.parseSession(m)
      if (ready && loginBusy) { loginBusy = false; loginPassword = "" }
      if (ready && view.kind === "home" && view.rows.length === 0) reload()
    } else if (m.type === "reply") {
      var cb = callbacks[m.id]
      delete callbacks[m.id]
      if (cb) cb(m.ok === true, m.ok === true ? m.data : Nav.str(m.error, 40))
      else if (m.ok !== true) showError(Nav.str(m.error, 40))
    } else if (m.type === "error") {
      showError(Nav.str(m.error, 40))
    }
  }

  function showError(code) {
    notice = strings.t(Nav.errorKey(code))
    noticeTimer.restart()
    if (!popupOpen && code === "streamFailed")
      notifyUser(strings.t("title"), notice)
  }

  Timer { id: noticeTimer; interval: 6000; onTriggered: root.notice = "" }

  Process {
    id: helper
    command: ["python3", "-I", root.script("navidrome-daemon")]
    running: true
    stdinEnabled: true
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(line) { root.onLine(line) }
    }
    stderr: SplitParser {
      splitMarker: "\n"
      onRead: function(line) { console.warn("navidrome:", line) }
    }
    onRunningChanged: {
      if (running) {
        var pending = root.outbox
        root.outbox = []
        for (var i = 0; i < pending.length; i++) helper.write(pending[i])
      } else {
        // Every waiting callback fails now instead of hanging forever.
        var cbs = root.callbacks
        root.callbacks = ({})
        for (var k in cbs) cbs[k](false, "helperDied")
        root.session = Nav.emptySession()
        restartTimer.interval = Math.min(30000, 1000 * Math.pow(2, Math.min(5, root.restarts)))
        root.restarts++
        restartTimer.start()
      }
    }
  }
  Timer { id: restartTimer; onTriggered: helper.running = true }
  // A helper that stays up a minute is healthy again.
  Timer { running: helper.running; interval: 60000; onTriggered: root.restarts = 0 }

  // ---------------------------------------------------------------- transport
  function toggle() { send("toggle") }
  function next() { send("next") }
  function previous() { send("previous") }
  function seek(sec) { send("seek", { seconds: sec }) }
  property double volumeTouched: 0
  function setVolume(v) {
    volumeTouched = Date.now()
    var vol = Math.max(0, Math.min(130, Math.round(v)))
    player = Object.assign({}, player, { volume: vol })   // shown at once, confirmed by the helper
    send("volume", { volume: vol })
  }
  function cycleRepeat() { send("repeat", {}) }
  function shuffleQueue() { send("shuffle", {}, function(ok) { if (ok && view.kind === "queue") reload() }) }
  function playSongs(songs, start) { send("playSongs", { songs: songs, start: start || 0 }, done) }
  function enqueue(songs) {
    send("enqueue", { songs: songs }, function(ok, err) {
      if (!ok) return showError(err)
      notice = strings.tn("notice.queued", songs.length).arg(Commons.I18n.formatNumber(songs.length))
      noticeTimer.restart()
    })
  }
  function playAlbum(id, shuffle) { send("playAlbum", { albumId: id, shuffle: !!shuffle }, done) }
  function playPlaylist(id, shuffle) { send("playPlaylist", { playlistId: id, shuffle: !!shuffle }, done) }
  function playArtist(id) { busyAction = "artist"; send("playArtist", { artistId: id }, done) }
  function playRandom() { busyAction = "random"; send("playRandom", { size: 100 }, done) }
  function playStarred() { busyAction = "starred"; send("playStarred", {}, done) }
  function playRadio(kind, item) {
    busyAction = "radio"
    send("playRadio", { kind: kind, itemId: item.id, seed: kind === "song" ? item : null,
                        artistName: kind === "song" ? item.artist : item.name }, done)
  }
  property string busyAction: ""
  function done(ok, err) {
    busyAction = ""
    if (!ok) showError(err)
  }

  function star(kind, item, on) {
    send("star", { kind: kind, itemId: item.id, on: on }, function(ok, err) {
      if (!ok) return showError(err)
      // Mirror the change in whatever list is showing.
      var list = view.rows
      for (var i = 0; i < list.length; i++)
        if (list[i].item && list[i].item.id === item.id) list[i].item.starred = on
      if (view.header && view.header.id === item.id) view.header.starred = on
      view = Object.assign({}, view)
    })
  }

  function onTrackChanged() {
    if (notifyTrack && !popupOpen && player.playing)
      notifyUser(song.title, song.artist + (song.album ? " — " + song.album : ""))
    if (view.kind === "queue") reload()
  }

  function notifyUser(title, body) {
    Quickshell.execDetached(["omarchy-notification-send", Nav.plain(title, 120), Nav.plain(body, 200)])
  }

  // ---------------------------------------------------------------- covers
  // coverId+size -> local file, fetched once by the helper and cached on disk.
  property var coverPaths: ({})
  property var coverWanted: ({})
  function cover(id, size) {
    if (!Nav.validId(id) || !ready) return ""
    var key = id + "@" + size
    var p = coverPaths[key]
    if (p) return "file://" + p
    // Called from bindings: the request itself must happen outside them.
    Qt.callLater(requestCover, id, size)
    return ""
  }
  function requestCover(id, size) {
    var key = id + "@" + size
    if (coverWanted[key] || coverPaths[key]) return
    coverWanted[key] = true
    send("cover", { coverId: id, size: size }, function(ok, data) {
      if (!ok || !data || typeof data.path !== "string" || data.path.indexOf("/") !== 0) {
        delete root.coverWanted[key]
        return
      }
      var next = Object.assign({}, root.coverPaths)
      next[key] = data.path
      root.coverPaths = next
    })
  }

  // ---------------------------------------------------------------- browsing
  // One view at a time; `stack` keeps where "back" goes.
  property var view: ({ kind: "home", title: "", rows: [], header: null, loading: false, error: "", param: "newest" })
  property var stack: []
  property int cursor: -1
  property string tab: "home"
  property string homeKind: "newest"
  property string query: ""
  property var allArtists: []
  property int reqSeq: 0

  function openTab(name) {
    tab = name
    stack = []
    query = ""
    show({ kind: name, param: name === "home" ? homeKind : "" })
  }

  function openItem(kind, item) {
    if (!item) return
    stack = stack.concat([view])
    show({ kind: kind, id: item.id, title: item.name || item.title || "" })
  }

  function back() {
    if (stack.length === 0) return false
    var prev = stack[stack.length - 1]
    stack = stack.slice(0, -1)
    view = prev
    cursor = -1
    return true
  }

  function reload() { show({ kind: view.kind, id: view.id, title: view.title, param: view.param }, true) }

  function show(spec, keepCursor) {
    var seq = ++reqSeq
    view = { kind: spec.kind, id: spec.id || "", title: spec.title || "", param: spec.param || "", rows: keepCursor ? view.rows : [],
             header: keepCursor ? view.header : null, loading: true, error: "" }
    if (!keepCursor) cursor = -1
    if (!ready) { view.loading = false; return }
    var k = spec.kind
    function land(ok, data, header) {
      if (seq !== reqSeq) return            // the user moved on meanwhile
      if (!ok) {
        view = Object.assign({}, view, { loading: false, error: strings.t(Nav.errorKey(data)) })
        return
      }
      var r = Nav.rows(k, data)
      view = Object.assign({}, view, { loading: false, rows: r, header: header || null })
    }
    if (k === "home") send("home", { kind: spec.param || "newest", size: 80 }, function(ok, d) { land(ok, d) })
    else if (k === "artists") {
      if (allArtists.length && keepCursor !== true) {
        land(true, { artists: Nav.filterArtists(allArtists, query) })
      } else send("artists", {}, function(ok, d) {
        if (ok) root.allArtists = d.artists
        land(ok, ok ? { artists: Nav.filterArtists(d.artists, root.query) } : d)
      })
    }
    else if (k === "playlists") send("playlists", {}, function(ok, d) { land(ok, d) })
    else if (k === "starred") send("starred", {}, function(ok, d) { land(ok, d) })
    else if (k === "queue") send("queue", {}, function(ok, d) {
      land(ok, d)
      if (ok && seq === reqSeq) cursor = Nav.num(d.index, -1, -1, 100000)
    })
    else if (k === "search") send("search", { query: query }, function(ok, d) { land(ok, d) })
    else if (k === "album") send("album", { albumId: spec.id }, function(ok, d) { land(ok, d, ok ? Object.assign({ kind: "album" }, d.album) : null) })
    else if (k === "artist") send("artist", { artistId: spec.id }, function(ok, d) { land(ok, d, ok ? Object.assign({ kind: "artist" }, d.artist) : null) })
    else if (k === "playlist") send("playlist", { playlistId: spec.id }, function(ok, d) { land(ok, d, ok ? Object.assign({ kind: "playlist" }, d.playlist) : null) })
  }

  function setQuery(q) {
    query = Nav.str(q, 200)
    if (tab === "artists") {
      if (view.kind === "artists") view = Object.assign({}, view, { rows: Nav.rows("artists", { artists: Nav.filterArtists(allArtists, query) }) })
      return
    }
    searchTimer.restart()
  }
  Timer {
    id: searchTimer
    interval: 300
    onTriggered: {
      if (root.query.trim() === "") { root.openTab(root.tab === "search" ? "home" : root.tab); return }
      if (root.view.kind !== "search") { root.stack = []; root.tab = "search" }
      root.show({ kind: "search" })
    }
  }

  function activate(row, modifiers) {
    var r = view.rows[row]
    if (!r) return
    if (r.kind === "song") {
      if (view.kind === "queue") send("jump", { index: row }, done)
      else {
        var s = Nav.songsOf(view.rows, row)
        if (modifiers & Qt.ShiftModifier) enqueue([r.item])
        else playSongs(s.songs, s.start)
      }
    } else if (r.kind === "album" || r.kind === "artist" || r.kind === "playlist") {
      if (modifiers & Qt.ShiftModifier) {
        if (r.kind === "album") playAlbum(r.item.id)
        else if (r.kind === "playlist") playPlaylist(r.item.id)
        else playArtist(r.item.id)
      } else openItem(r.kind, r.item)
    }
  }

  // ---------------------------------------------------------------- login
  property string loginServer: ""
  property string loginUser: ""
  property string loginPassword: ""
  property bool loginBusy: false
  property string loginError: ""
  function login() {
    if (loginBusy) return
    loginBusy = true
    loginError = ""
    send("login", { server: loginServer, user: loginUser, password: loginPassword }, function(ok, err) {
      root.loginBusy = false
      if (!ok) root.loginError = strings.t(Nav.errorKey(err))
      else { root.loginPassword = ""; root.openTab("home") }
    })
  }
  function logout() {
    send("logout", {}, function() {
      root.allArtists = []; root.coverPaths = ({}); root.coverWanted = ({})
      root.view = { kind: "home", title: "", rows: [], header: null, loading: false, error: "", param: root.homeKind }
    })
  }

  // ---------------------------------------------------------------- popup
  property bool popupOpen: false
  function close() { popupOpen = false }
  onPopupOpenChanged: {
    if (!popupOpen) return
    if (ready && view.rows.length === 0 && !view.loading) reload()
    if (!ready) { loginServer = loginServer || session.server; loginUser = loginUser || session.user }
  }

  // Shape the bar uses to route the shell's summon/hide/toggle IPC.
  readonly property bool opened: popupOpen
  function open() { popupOpen = true }

  // ---------------------------------------------------------------- bar
  readonly property bool idle: !song
  visible: !(hideWhenIdle && idle && session.state !== "loggedOut")

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // md-play / md-pause / md-music_note
    readonly property string glyph: root.idle ? "\u{F0387}" : (root.player.playing ? "\u{F03E4}" : "\u{F040A}")
    readonly property string label: root.vertical ? "" : Nav.barLabel(root.labelMode, root.song, root.labelMax)
    text: glyph + (label !== "" ? " " + label : "")
    dimmed: root.idle || !root.player.playing
    foreground: root.player.playing ? Commons.Color.accent : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
    tooltipText: {
      var t = root.song ? (root.song.title + (root.song.artist ? "\n" + root.song.artist : "")) : strings.t("tooltip.idle")
      if (root.session.state === "loggedOut") t = strings.t("tooltip.loggedOut")
      return t + "\n" + strings.t("tooltip.hint")
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.toggle()
      else if (mouseButton === Qt.MiddleButton) root.next()
      else root.popupOpen = !root.popupOpen
    }
    onWheelMoved: function(delta) {
      if (!root.song) return
      root.setVolume(Math.max(0, Math.min(100, root.player.volume + (delta > 0 ? 5 : -5))))
    }
  }

  // ---------------------------------------------------------------- look
  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.5)
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property color hoverFill: Qt.rgba(fg.r, fg.g, fg.b, 0.07)
  readonly property color selectFill: Qt.rgba(accent.r, accent.g, accent.b, 0.16)
  readonly property int rowH: Style.space(46)
  readonly property int thumb: Style.space(36)

  component Label: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
    maximumLineCount: 1
  }

  // Small round icon button, glyph only.
  component Icon: Item {
    id: ic
    property string glyph: ""
    property string tip: ""
    property bool on: false
    property bool big: false
    property color tint: on ? root.accent : root.fg
    signal clicked()
    implicitWidth: (big ? Style.space(44) : Style.space(30))
    implicitHeight: implicitWidth
    Rectangle {
      anchors.fill: parent
      radius: width / 2
      color: icMouse.containsMouse ? root.hoverFill : "transparent"
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: ic.glyph
      color: ic.enabled ? ic.tint : root.dim
      font.family: Style.font.family
      font.pixelSize: ic.big ? Style.font.icon * 1.6 : Style.font.icon
      scale: icMouse.pressed ? 0.9 : 1
      Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }
    }
    MouseArea {
      id: icMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: ic.clicked()
    }
    PanelToolTip { visible: icMouse.containsMouse && ic.tip !== ""; text: ic.tip }
  }

  component Cover: Rectangle {
    id: cv
    property string coverId: ""
    property int size: 96
    property string fallback: "\u{F0025}"
    radius: Style.space(6)
    color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08)
    clip: true
    Text {
      anchors.centerIn: parent
      visible: img.status !== Image.Ready
      textFormat: Text.PlainText
      text: cv.fallback
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Math.max(Style.font.body, cv.width * 0.4)
    }
    Image {
      id: img
      anchors.fill: parent
      source: root.cover(cv.coverId, cv.size)
      sourceSize.width: cv.size
      sourceSize.height: cv.size
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: true
      opacity: status === Image.Ready ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
    }
  }

  component Chip: Button {
    property string glyph: ""
    property string label: ""
    iconText: glyph
    text: label
    bordered: true
    foreground: root.fg
    accent: Commons.Color.accent
    fontSize: Style.font.bodySmall
  }

  KeyboardPanel {
    id: panel
    anchorItem: root
    owner: root
    bar: root.bar
    open: root.popupOpen
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(520))
    contentHeight: panel.fittedContentHeight(Style.space(680))

    content: PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      implicitHeight: Style.space(680)
      blocked: searchField.activeFocus || loginBox.typing
      property bool fromReturn: false

      onCloseRequested: { if (!root.back()) root.close() }
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) {
          root.cursor = Nav.moveCursor(root.view.rows, root.cursor, dy)
          if (root.cursor >= 0) list.positionViewAtIndex(root.cursor, ListView.Contain)
        } else if (dx !== 0) {
          var tabs = ["home", "artists", "playlists", "starred", "queue"]
          var i = tabs.indexOf(root.tab)
          root.openTab(tabs[(i + dx + tabs.length) % tabs.length])
        }
      }
      onReturnRequested: fromReturn = true
      onActivateRequested: function(mods) {
        if (fromReturn && root.cursor >= 0) root.activate(root.cursor, mods)
        else if (!fromReturn) root.toggle()
        fromReturn = false
      }
      onTabRequested: function(direction) {
        if (root.bar && typeof root.bar.switchPanelFrom === "function") root.bar.switchPanelFrom(root, direction)
      }
      onTextKey: function(t) {
        if (t === "/") searchField.forceActiveFocus()
        else if (t === "n") root.next()
        else if (t === "p") root.previous()
        else if (t === "f" && root.song) root.star("song", root.song, !root.song.starred)
        else if (t === "r") root.reload()
        else if (t === "s") root.shuffleQueue()
        else if (t === "+" || t === "=") root.setVolume(Math.min(100, root.player.volume + 5))
        else if (t === "-") root.setVolume(Math.max(0, root.player.volume - 5))
      }

      // ------------------------------------------------ login
      Column {
        id: loginBox
        visible: !root.ready
        readonly property bool typing: serverField.activeFocus || userField.activeFocus || passField.activeFocus
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(10)

        Row {
          spacing: Style.space(10)
          Label { text: "\u{F075A}"; font.pixelSize: Style.font.icon * 1.6; color: root.accent }
          Column {
            Label { text: strings.t("title"); font.pixelSize: Style.font.subtitle; font.bold: true }
            Label {
              text: root.session.state === "connecting" || root.session.state === "starting" ? strings.t("login.connecting")
                  : root.session.state === "error" ? strings.t(Nav.errorKey(root.session.error))
                  : strings.t("login.intro")
              color: root.session.state === "error" ? root.urgent : root.dim
              font.pixelSize: Style.font.bodySmall
            }
          }
        }
        Label { text: strings.t("login.server"); color: root.dim; font.pixelSize: Style.font.bodySmall }
        TextField {
          id: serverField
          width: parent.width
          placeholderText: "https://music.example.org"
          text: root.loginServer
          onTextEdited: root.loginServer = text
          onAccepted: userField.forceActiveFocus()
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
        Label { text: strings.t("login.user"); color: root.dim; font.pixelSize: Style.font.bodySmall }
        TextField {
          id: userField
          width: parent.width
          text: root.loginUser
          onTextEdited: root.loginUser = text
          onAccepted: passField.forceActiveFocus()
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
        Label { text: strings.t("login.password"); color: root.dim; font.pixelSize: Style.font.bodySmall }
        TextField {
          id: passField
          width: parent.width
          password: true
          text: root.loginPassword
          onTextEdited: root.loginPassword = text
          onAccepted: root.login()
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
        Row {
          spacing: Style.space(8)
          Chip {
            glyph: "\u{F0342}"
            label: root.loginBusy ? strings.t("login.busy") : strings.t("login.submit")
            enabled: !root.loginBusy && root.loginServer !== "" && root.loginUser !== "" && root.loginPassword !== ""
            onClicked: root.login()
          }
          Chip {
            visible: root.session.state === "error"
            glyph: "\u{F0450}"
            label: strings.t("login.retry")
            onClicked: root.send("retry")
          }
        }
        Label {
          width: parent.width
          visible: root.loginError !== ""
          text: root.loginError
          color: root.urgent
          wrapMode: Text.WordWrap
          maximumLineCount: 3
        }
        Label {
          width: parent.width
          text: strings.t("login.keyring")
          color: root.dim
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
          maximumLineCount: 4
        }
      }

      // ------------------------------------------------ player + library
      Column {
        id: main
        visible: root.ready
        anchors.fill: parent
        spacing: Style.space(10)

        // Now playing
        Item {
          id: now
          width: parent.width
          height: nowCover.height
          Cover {
            id: nowCover
            width: Style.space(92); height: width
            size: 300
            coverId: root.song ? root.song.coverArt : ""
            fallback: "\u{F075A}"
          }
          Column {
            anchors.left: nowCover.right
            anchors.leftMargin: Style.space(12)
            anchors.right: starBtn.left
            anchors.rightMargin: Style.space(4)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(3)
            Label {
              width: parent.width
              text: root.song ? root.song.title : strings.t("now.idle")
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }
            Label {
              width: parent.width
              visible: !!root.song
              text: root.song ? root.song.artist : ""
              color: artistMouse.containsMouse ? root.accent : root.fg
              MouseArea {
                id: artistMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: !!root.song && root.song.artistId !== ""
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: root.openItem("artist", { id: root.song.artistId, name: root.song.artist })
              }
            }
            Row {
              width: parent.width
              spacing: Style.space(6)
              visible: !!root.song
              Label {
                width: Math.min(implicitWidth, parent.width - fmtPill.width - Style.space(6))
                text: root.song ? root.song.album + (root.song.year ? " · " + root.song.year : "") : ""
                color: albumMouse.containsMouse ? root.accent : root.dim
                font.pixelSize: Style.font.bodySmall
                MouseArea {
                  id: albumMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  enabled: !!root.song && root.song.albumId !== ""
                  cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onClicked: root.openItem("album", { id: root.song.albumId, name: root.song.album })
                }
              }
              Rectangle {
                id: fmtPill
                visible: !!root.song && root.song.format !== ""
                anchors.verticalCenter: parent.verticalCenter
                width: fmtText.implicitWidth + Style.space(10)
                height: fmtText.implicitHeight + Style.space(2)
                radius: height / 2
                color: "transparent"
                border.color: root.dim
                border.width: 1
                Label {
                  id: fmtText
                  anchors.centerIn: parent
                  text: root.song ? root.song.format : ""
                  color: root.dim
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }
          Icon {
            id: starBtn
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: !!root.song
            glyph: root.song && root.song.starred ? "\u{F02D1}" : "\u{F02D5}"
            on: !!root.song && root.song.starred
            tip: strings.t(root.song && root.song.starred ? "action.unstar" : "action.star")
            onClicked: root.star("song", root.song, !root.song.starred)
          }
        }

        // Progress
        Item {
          width: parent.width
          height: seekBar.implicitHeight + timeRow.implicitHeight
          visible: !!root.song
          PanelSlider {
            id: seekBar
            width: parent.width
            bar: root.bar
            minimum: 0
            maximum: Math.max(1, root.player.duration)
            value: root.player.position
            step: 1
            onReleased: function(v) { root.seek(v) }
          }
          Item {
            id: timeRow
            anchors.top: seekBar.bottom
            width: parent.width
            implicitHeight: posLabel.implicitHeight
            Label { id: posLabel; text: Nav.time(seekBar.dragging ? seekBar.liveValue : root.player.position); color: root.dim; font.pixelSize: Style.font.caption }
            Label {
              anchors.right: parent.right
              text: "-" + Nav.time(root.player.duration - (seekBar.dragging ? seekBar.liveValue : root.player.position))
              color: root.dim
              font.pixelSize: Style.font.caption
            }
          }
        }

        // Controls
        Item {
          width: parent.width
          height: playBtn.height
          Row {
            anchors.centerIn: parent
            spacing: Style.space(8)
            Icon {
              anchors.verticalCenter: parent.verticalCenter
              glyph: "\u{F049D}"
              tip: strings.t("action.shuffleQueue")
              enabled: root.player.count - root.player.index > 2
              onClicked: root.shuffleQueue()
            }
            Icon { anchors.verticalCenter: parent.verticalCenter; glyph: "\u{F04AE}"; tip: strings.t("action.previous"); enabled: !!root.song; onClicked: root.previous() }
            Icon {
              id: playBtn
              big: true
              glyph: root.player.playing ? "\u{F03E5}" : "\u{F040C}"
              tint: root.accent
              tip: strings.t(root.player.playing ? "action.pause" : (root.song ? "action.play" : "action.random"))
              onClicked: root.toggle()
            }
            Icon { anchors.verticalCenter: parent.verticalCenter; glyph: "\u{F04AD}"; tip: strings.t("action.next"); enabled: !!root.song; onClicked: root.next() }
            Icon {
              anchors.verticalCenter: parent.verticalCenter
              glyph: root.player.repeat === "one" ? "\u{F0458}" : root.player.repeat === "all" ? "\u{F0456}" : "\u{F0457}"
              on: root.player.repeat !== "off"
              tip: strings.t("repeat." + root.player.repeat)
              onClicked: root.cycleRepeat()
            }
          }
          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)
            Icon {
              anchors.verticalCenter: parent.verticalCenter
              glyph: root.player.volume === 0 ? "\u{F0581}" : "\u{F057E}"
              tip: strings.t("action.volume").arg(root.player.volume)
              property int before: 80
              onClicked: {
                if (root.player.volume > 0) { before = root.player.volume; root.setVolume(0) }
                else root.setVolume(before || 80)
              }
            }
            PanelSlider {
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(84)
              bar: root.bar
              minimum: 0; maximum: 100; step: 1; integer: true
              value: Math.min(100, root.player.volume)
              onMoved: function(v) { root.setVolume(v) }
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Search
        TextField {
          id: searchField
          width: parent.width
          placeholderText: strings.t(root.tab === "artists" ? "search.filterArtists" : "search.placeholder")
          text: root.query
          onTextEdited: root.setQuery(text)
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          Keys.onEscapePressed: function(event) {
            if (text !== "") root.setQuery("")
            keys.forceActiveFocus()
            event.accepted = true
          }
          Keys.onDownPressed: { keys.forceActiveFocus(); root.cursor = Nav.moveCursor(root.view.rows, -1, 1) }
          onAccepted: { keys.forceActiveFocus(); root.cursor = Nav.moveCursor(root.view.rows, -1, 1) }
        }

        // Tabs, and the account at the end
        Item {
        width: parent.width
        height: tabs.implicitHeight
        Row {
          id: tabs
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          Repeater {
            model: [
              { key: "home", glyph: "\u{F0025}" },
              { key: "artists", glyph: "\u{F0803}" },
              { key: "playlists", glyph: "\u{F0CB8}" },
              { key: "starred", glyph: "\u{F02D1}" },
              { key: "queue", glyph: "\u{F0411}" }
            ]
            delegate: Button {
              required property var modelData
              width: (tabs.width - tabs.spacing * 4) / 5
              horizontalPadding: Style.space(6)
              iconText: modelData.glyph
              text: strings.t("tab." + modelData.key)
              selected: root.tab === modelData.key
              foreground: root.fg
              accent: Commons.Color.accent
              fontSize: Style.font.bodySmall
              onClicked: root.openTab(modelData.key)
            }
          }
        }

        }

        // Context bar: back + title, or home filters, or quick actions
        Item {
          id: ctx
          width: parent.width
          height: Style.space(32)
          Row {
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)
            visible: root.stack.length > 0
            Icon { glyph: "\u{F004D}"; tip: strings.t("action.back"); onClicked: root.back() }
            Label {
              anchors.verticalCenter: parent.verticalCenter
              width: ctx.width - Style.space(40)
              text: root.view.header ? root.view.header.name : root.view.title
              font.bold: true
            }
          }
          Row {
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)
            visible: root.stack.length === 0 && root.view.kind === "home"
            Repeater {
              model: ["newest", "recent", "frequent", "random"]
              delegate: Chip {
                required property string modelData
                label: strings.t("home." + modelData)
                selected: root.homeKind === modelData
                onClicked: { root.homeKind = modelData; root.show({ kind: "home", param: modelData }) }
              }
            }
          }
          Row {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            spacing: Style.space(4)
            visible: root.stack.length === 0
            Icon {
              visible: root.view.kind === "home"
              anchors.verticalCenter: parent.verticalCenter
              glyph: "\u{F0343}"
              tip: strings.t("action.logout").arg(root.session.user).arg(root.session.server)
              onClicked: root.logout()
            }
            Chip {
              visible: root.view.kind === "home"
              glyph: "\u{F01CE}"
              label: root.busyAction === "random" ? strings.t("state.loading") : strings.t("action.random")
              onClicked: root.playRandom()
            }
            Chip {
              visible: root.view.kind === "starred"
              glyph: "\u{F049D}"
              label: root.busyAction === "starred" ? strings.t("state.loading") : strings.t("action.shuffleStarred")
              onClicked: root.playStarred()
            }
            Chip {
              visible: root.view.kind === "queue" && root.player.count > 0
              glyph: "\u{F0156}"
              label: strings.t("action.clearQueue")
              onClicked: root.send("stop", {}, function() { root.reload() })
            }
          }
        }

        // Header of an album / artist / playlist page
        Item {
          id: hdr
          width: parent.width
          visible: !!root.view.header
          height: visible ? Style.space(84) : 0
          readonly property var h: root.view.header
          Cover {
            id: hdrCover
            width: Style.space(84); height: width
            size: 300
            coverId: hdr.h ? hdr.h.coverArt || "" : ""
            fallback: hdr.h && hdr.h.kind === "artist" ? "\u{F0803}" : hdr.h && hdr.h.kind === "playlist" ? "\u{F0CB8}" : "\u{F0025}"
          }
          Column {
            anchors.left: hdrCover.right
            anchors.leftMargin: Style.space(12)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)
            Label {
              width: parent.width
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              text: {
                var h = hdr.h
                if (!h) return ""
                if (h.kind === "artist") return strings.tn("count.albums", root.view.rows.length).arg(root.view.rows.length)
                var n = h.songCount || root.view.rows.length
                var parts = []
                if (h.kind === "album" && h.artist) parts.push(h.artist)
                if (h.year) parts.push(String(h.year))
                parts.push(strings.tn("count.songs", n).arg(Commons.I18n.formatNumber(n)))
                if (h.duration) parts.push(Nav.time(h.duration))
                return parts.join(" · ")
              }
            }
            Row {
              spacing: Style.space(6)
              Chip {
                visible: hdr.h && hdr.h.kind !== "artist"
                glyph: "\u{F040A}"
                label: strings.t("action.play")
                onClicked: hdr.h.kind === "album" ? root.playAlbum(hdr.h.id) : root.playPlaylist(hdr.h.id)
              }
              Chip {
                glyph: "\u{F049D}"
                label: root.busyAction === "artist" ? strings.t("state.loading") : strings.t("action.shuffle")
                onClicked: hdr.h.kind === "album" ? root.playAlbum(hdr.h.id, true)
                         : hdr.h.kind === "playlist" ? root.playPlaylist(hdr.h.id, true) : root.playArtist(hdr.h.id)
              }
              Chip {
                visible: hdr.h && hdr.h.kind === "artist"
                glyph: "\u{F0439}"
                label: root.busyAction === "radio" ? strings.t("state.loading") : strings.t("action.radio")
                onClicked: root.playRadio("artist", hdr.h)
              }
              Icon {
                visible: hdr.h && hdr.h.kind !== "playlist"
                glyph: hdr.h && hdr.h.starred ? "\u{F02D1}" : "\u{F02D5}"
                on: !!hdr.h && hdr.h.starred === true
                tip: strings.t(hdr.h && hdr.h.starred ? "action.unstar" : "action.star")
                onClicked: root.star(hdr.h.kind, hdr.h, !hdr.h.starred)
              }
            }
          }
        }

        // The list
        Item {
          width: parent.width
          height: main.height - y
          ListView {
            id: list
            anchors.fill: parent
            clip: true
            model: root.view.rows
            boundsBehavior: Flickable.StopAtBounds
            reuseItems: true
            cacheBuffer: root.rowH * 6
            delegate: Item {
              id: row
              required property var modelData
              required property int index
              readonly property var it: modelData.item
              readonly property bool isSong: modelData.kind === "song"
              readonly property bool current: isSong && root.song && it.id === root.song.id
                                              && (root.view.kind !== "queue" || index === root.player.index)
              width: list.width
              height: modelData.kind === "header" ? Style.space(30) : root.rowH

              Label {
                visible: row.modelData.kind === "header"
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Style.space(4)
                text: row.modelData.kind === "header"
                      ? strings.t(row.modelData.label) + (row.modelData.count ? " · " + row.modelData.count : "") : ""
                color: root.dim
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }

              Rectangle {
                visible: row.modelData.kind !== "header"
                anchors.fill: parent
                radius: Style.space(6)
                color: root.cursor === row.index ? root.selectFill : rowMouse.containsMouse ? root.hoverFill : "transparent"
              }

              MouseArea {
                id: rowMouse
                visible: row.modelData.kind !== "header"
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                cursorShape: Qt.PointingHandCursor
                onClicked: function(mouse) {
                  root.cursor = row.index
                  root.activate(row.index, mouse.button === Qt.MiddleButton ? Qt.ShiftModifier : mouse.modifiers)
                }
              }

              Cover {
                id: rowCover
                visible: row.modelData.kind !== "header" && !(row.isSong && (root.view.kind === "album"))
                anchors.left: parent.left
                anchors.leftMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                width: visible ? root.thumb : 0
                height: root.thumb
                radius: row.modelData.kind === "artist" ? width / 2 : Style.space(4)
                size: 96
                coverId: row.it && visible ? row.it.coverArt || "" : ""
                fallback: row.modelData.kind === "artist" ? "\u{F0803}" : row.modelData.kind === "playlist" ? "\u{F0CB8}"
                          : row.isSong ? "\u{F0387}" : "\u{F0025}"
              }
              Label {
                id: trackNo
                visible: row.isSong && root.view.kind === "album"
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: visible ? Style.space(36) : 0
                horizontalAlignment: Text.AlignHCenter
                text: row.current ? (root.player.playing ? "\u{F03E4}" : "\u{F040A}") : (row.it && row.it.track ? row.it.track : "")
                color: row.current ? root.accent : root.dim
              }

              Column {
                visible: row.modelData.kind !== "header"
                anchors.left: trackNo.visible ? trackNo.right : rowCover.right
                anchors.leftMargin: Style.space(10)
                anchors.right: tail.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)
                Label {
                  width: parent.width
                  text: row.it ? (row.it.title || row.it.name || "") : ""
                  color: row.current ? root.accent : root.fg
                  font.bold: row.current
                }
                Label {
                  width: parent.width
                  color: root.dim
                  font.pixelSize: Style.font.bodySmall
                  visible: text !== ""
                  text: {
                    var it = row.it
                    if (!it) return ""
                    var k = row.modelData.kind
                    if (k === "song") return root.view.kind === "album" ? (it.artist !== (root.view.header ? root.view.header.artist : "") ? it.artist : "")
                                                                         : it.artist + (it.album ? " — " + it.album : "")
                    if (k === "album") return it.artist + (it.year ? " · " + it.year : "")
                    if (k === "artist") return it.albumCount ? strings.tn("count.albums", it.albumCount).arg(it.albumCount) : ""
                    if (k === "playlist") return strings.tn("count.songs", it.songCount).arg(Commons.I18n.formatNumber(it.songCount))
                    return ""
                  }
                }
              }

              // Right side: duration, or actions on hover
              Item {
                id: tail
                visible: row.modelData.kind !== "header"
                anchors.right: parent.right
                anchors.rightMargin: Style.space(4)
                anchors.verticalCenter: parent.verticalCenter
                width: actions.visible ? actions.width : durLabel.width
                height: parent.height
                readonly property bool hot: rowMouse.containsMouse || actionsHover.hovered || root.cursor === row.index
                HoverHandler { id: actionsHover }
                Label {
                  id: durLabel
                  visible: !actions.visible
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  text: row.it && row.isSong ? Nav.time(row.it.duration) : row.it && row.it.starred ? "\u{F02D1}" : ""
                  color: row.it && !row.isSong ? root.accent : root.dim
                  font.pixelSize: Style.font.bodySmall
                }
                Row {
                  id: actions
                  visible: tail.hot
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  Icon {
                    visible: row.isSong && root.view.kind !== "queue"
                    glyph: "\u{F0411}"
                    tip: strings.t("action.enqueue")
                    onClicked: root.enqueue([row.it])
                  }
                  Icon {
                    visible: row.isSong || row.modelData.kind === "artist"
                    glyph: "\u{F0439}"
                    tip: strings.t("action.radio")
                    onClicked: root.playRadio(row.isSong ? "song" : "artist", row.it)
                  }
                  Icon {
                    visible: row.modelData.kind === "album" || row.modelData.kind === "playlist"
                    glyph: "\u{F040A}"
                    tip: strings.t("action.play")
                    onClicked: row.modelData.kind === "album" ? root.playAlbum(row.it.id) : root.playPlaylist(row.it.id)
                  }
                  Icon {
                    visible: row.modelData.kind !== "playlist" && root.view.kind !== "queue"
                    glyph: row.it && row.it.starred ? "\u{F02D1}" : "\u{F02D5}"
                    on: !!row.it && row.it.starred === true
                    tip: strings.t(row.it && row.it.starred ? "action.unstar" : "action.star")
                    onClicked: root.star(row.modelData.kind, row.it, !row.it.starred)
                  }
                  Icon {
                    visible: root.view.kind === "queue"
                    glyph: "\u{F0156}"
                    tip: strings.t("action.remove")
                    onClicked: root.send("remove", { index: row.index }, function() { root.reload() })
                  }
                }
              }
            }

            Label {
              anchors.centerIn: parent
              width: parent.width - Style.space(40)
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              maximumLineCount: 4
              visible: list.count === 0
              color: root.view.error !== "" ? root.urgent : root.dim
              text: root.view.loading ? strings.t("state.loading")
                  : root.view.error !== "" ? root.view.error
                  : strings.t("empty." + root.view.kind)
            }
          }
        }
      }

      // Notice toast (errors, "added to queue")
      Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(8)
        width: Math.min(parent.width - Style.space(20), noticeText.implicitWidth + Style.space(24))
        height: noticeText.implicitHeight + Style.space(12)
        radius: height / 2
        color: Commons.Color.popups.background
        border.color: root.accent
        border.width: 1
        opacity: root.notice !== "" ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
        Label {
          id: noticeText
          anchors.centerIn: parent
          width: Math.min(implicitWidth, parent.width - Style.space(24))
          text: root.notice
        }
      }
    }
  }

  // Shell-wide shortcuts: `omarchy-shell arthur-pbty.navidrome toggle` etc.
  ShellIpc {
    target: "arthur-pbty.navidrome"
    function toggle(): void { root.toggle() }
    function next(): void { root.next() }
    function previous(): void { root.previous() }
    function open(): void { root.popupOpen = true }
    function close(): void { root.popupOpen = false }
    function random(): void { root.playRandom() }
    function star(): void { if (root.song) root.star("song", root.song, !root.song.starred) }
    function status(): string {
      if (!root.song) return root.session.state
      return (root.player.playing ? "playing" : "paused") + ": " + root.song.artist + " - " + root.song.title
    }
  }
}
