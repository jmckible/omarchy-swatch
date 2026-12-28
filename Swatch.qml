import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import "SwatchModel.js" as Model

// Swatch: try the theme on. The candidate's wallpaper takes the stage between
// two slanted seams, a sliver of each neighbour outside them; the shell retints to its palette while you scrub, and a filmstrip running through
// a fixed gate is the only chrome that isn't the theme itself.
Item {
  id: root

  // Injected by the shell's plugin Loader.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null
  property bool opened: false            // read by shell.isPluginOpen()

  readonly property string home: Quickshell.env("HOME")

  // Index and view state.
  property var preferences: ({version: 1, favorites: [], hidden: {}})
  property bool preferencesReady: false
  property real collectionOpacity: 1
  property real collectionOffset: 0
  property bool favoritesOnly: false
  property bool openingIndexReady: false
  property bool openingFavoritesSettled: false
  property bool showHidden: false
  readonly property int selectedHiddenCount: selected ? (selected.hiddenCount || 0) : 0
  readonly property int hiddenFooterHeight: selectedHiddenCount > 0 && !showHidden ? root.sp(30) : 0
  property string curationMessage: ""
  onCurationMessageChanged: if (curationMessage) curationNotice.restart()
  Timer { id: curationNotice; interval: 5000; onTriggered: root.curationMessage = "" }
  property var undoHide: null
  readonly property bool backgroundHidden: !!selected && Model.isHidden(preferences, selected.name, selectedBackground)
  // Stars are read from preferences, never from `rows`. Starring leaves the
  // strip holding the same themes in the same order, and replacing its model to
  // carry one flag resets the ListView to its first card for a frame before
  // rebuild re-centres it — the strip visibly jumps. So a toggle retints labels
  // in place, and `rows[i].favorite` is left stale until the next rebuild.
  readonly property bool selectedFavorite: !!selected && isFavorite(selected.name)
  function isFavorite(name) { return preferences.favorites.indexOf(name) !== -1 }
  // Names the theme a toggle just starred or unstarred, for exactly the
  // synchronous write of the new preferences. The stars that animate are the
  // ones gated on it; delegate reuse and rebuilds also move what a star reads,
  // and those must still snap.
  property string favoritePulse: ""
  property bool favoritePulseOn: false
  property var curatedThemes: []
  property var themes: []
  property string loadedIndex: ""
  property var rows: []
  readonly property var blankRow: ({name: "", colors: {}, previewKey: ""})
  property bool searching: false
  property string filterText: ""
  property int selectedIndex: -1
  property int bgIndex: 0
  property string currentTheme: ""
  property string currentBackground: ""
  property string pickDir: ""
  property string thumbsDir: ""
  property int cacheGen: 0    // ticks while thumbs.sh lands derivatives; failed loads retry on it
  property bool applying: false
  property string applyTarget: ""   // the background we are waiting to see land

  // Exit: the seams slide off both edges and leave the wallpaper alone on the
  // screen. It never moves while they do — the centre panel is fitted to the
  // full screen and only clipped — so what is left is already the desktop that is a
  // moment away, and it stays up, opaque, until the real swap has landed under
  // it. Black is only for an intro, where the desktop underneath is not our still.
  property real blackout: 0
  property bool liftPending: false
  readonly property int holdFloorMs: 180

  // The desktop can be black for a while after its background is swapped: an
  // instant change empties the shell's layer at once and fills it when the new
  // image is ready, which took anywhere from 0.13 to 3.2 s and is reported
  // nowhere. So the exit leaves an understudy: the same wallpaper on a layer of
  // its own, over the desktop's and under the bar and the windows. The stage
  // lifts onto that as soon as it is up, and it bows out once the real one has
  // had time to arrive behind it.
  property string underKey: ""
  property bool underReady: false
  property real underOpacity: 1
  function dropUnderstudy() {
    underHold.stop(); underOut.stop(); underDeadline.stop()
    underKey = ""
    underReady = false
    underOpacity = 1
  }
  Timer { id: underDeadline; interval: 2000; onTriggered: { root.underReady = true; root.liftIfPending() } }
  Timer { id: underHold; interval: 5000; onTriggered: underOut.restart() }
  NumberAnimation { id: underOut; target: root; property: "underOpacity"; to: 0; duration: root.motion(250); onFinished: root.dropUnderstudy() }

  // When the chosen background has an intro, stock plays it (omarchy-theme-set
  // for a new theme, omarchy-theme-bg-set for the current one; see apply.sh)
  // and the desktop under the black is not our still: the shell holds a cover
  // of the outgoing wallpaper until OWE reports the clip moving, then fades it
  // over 420 ms. Lifting on the link would uncover the old wallpaper, so when
  // land.sh reports the cover "pending" the screen goes to black, holds, and
  // then lifts straight onto the playing clip — the stage is dropped first,
  // because its still is the clip's last frame, not what is on screen. A shell
  // without that IPC never answers "pending", and the link alone decides.
  property bool introSeen: false
  property bool introWaiting: false

  // Which strip the last move was in, and which way. The transition follows the
  // axis you pressed: themes are a horizontal filmstrip, backgrounds a vertical
  // one, so the motion itself says which list you are moving through.
  property string scrubAxis: "theme"
  property int scrubDir: 1
  property bool viewReady: false
  property bool rebuilding: false
  // True from open() until the first wallpaper has actually been shown, so
  // that one hand-off is a cut rather than a transition. See the slot Behavior.
  property bool landing: false
  property bool scrubQuick: false   // a jump or a burst, not a deliberate step

  // Hyprland's animations being off is how someone asks for a still desktop, so
  // here too: every move is a cut, and clips stay on their stills, as the
  // desktop's do. Undefined on a shell too old to know, which means motion.
  readonly property bool reduceMotion: Style.reduceMotion === true
  function motion(ms) { return reduceMotion ? 0 : ms }

  // The stage is a carousel cut by slanted seams: the selected theme between
  // two of them, a dimmed sliver of each neighbour outside. Panels sit at
  // integer positions on an endless line. `seamTarget` is the selected one and
  // `seamPos` is where the view has got to, so a move is one number chasing
  // another, and a key pressed mid-move retargets the slide instead of
  // cancelling it. Panel v spans seamX(v - seamPos) to seamX(v + 1 - seamPos).
  // `seamRest` is where the selection last stood still: only it and its
  // neighbours load at screen size, so a held arrow decodes nothing but thumbs.
  property int seamTarget: 0
  property real seamPos: 0
  property int seamRest: 0
  property real seamOpen: 1     // 1: seams off both edges, the wallpaper alone
  readonly property real seamLean: panel.height * rake / 2
  readonly property int seamBand: sp(6)
  // At mid-height. Never narrower than the lean, or the bottom of the left
  // sliver and the top of the right one would taper to nothing.
  readonly property real sliver: Math.max(panel.width * 0.06, seamLean + sp(10))
  function seamX(d) {
    var off = seamLean + seamBand
    var a = sliver + (-off - sliver) * seamOpen
    var b = panel.width - a
    if (d <= -1) return -off
    if (d <= 0) return -off + (a + off) * (d + 1)
    if (d <= 1) return a + (b - a) * d
    if (d <= 2) return b + (panel.width + off - b) * (d - 1)
    return panel.width + off
  }
  // A share of what is left each frame, by elapsed time, rather than an ease
  // restarted by every key: it keeps its speed when the target moves on.
  FrameAnimation {
    id: seamRun
    running: root.seamPos !== root.seamTarget
    onTriggered: {
      root.seamPos = Model.chase(root.seamPos, root.seamTarget, frameTime)
      if (root.seamPos !== root.seamTarget) return
      root.stageBackground()
      root.liftIfPending()
    }
  }
  // How far the picture in panel `off` places from the view leans that way. It
  // is zero in the centre: a selection at rest is where the desktop puts it.
  function seamShift(off) {
    return Model.parallax(off, seamX(off) - seamLean, seamX(off + 1) + seamLean, panel.width)
  }
  // Longer than the gap between auto-repeats, shorter than a deliberate step.
  Timer { id: seamSettle; interval: 90; onTriggered: root.seamRest = root.seamTarget }
  NumberAnimation { id: seamsIn; target: root; property: "seamOpen"; to: 0; duration: root.motion(320); easing.type: Easing.OutCubic }

  // One step in `dir`, however far the selection jumped. The view may trail by
  // several panels under a held arrow, and passes through every one of them.
  function slideSeams(dir) {
    seamTarget += dir
    if (!viewReady) { restSeams(); return }
    if (reduceMotion) seamPos = seamTarget
    seamSettle.restart()
  }
  // Which side of the centre panel a point on the stage is: -1, 0 or 1.
  function sideAt(x, y) {
    var edge = seamLean - rake * y
    return x < seamX(0) + edge ? -1 : x > seamX(1) + edge ? 1 : 0
  }
  function stageClicked(x, y) {
    var side = rows.length > 1 ? sideAt(x, y) : 0
    if (side) move(side, true)
    else dismiss()
  }
  function restSeams() {
    seamSettle.stop()
    seamPos = seamTarget
    seamRest = seamTarget
  }

  // Backgrounds wipe inside the centre panel: an alpha ramp and one threshold
  // swept across it. maskSpreadAtMin is the softness of the leading edge.
  property real wipeT: 0
  property bool wiping: false

  // The strip lands in 160 ms, and it is the thing your hand is driving, so a
  // wipe much longer than that stops being the same gesture and becomes an
  // animation you wait through. Duration tracks how fast you are moving, and
  // the edge softens as it shortens — a hard line at speed is a strobe, a wide
  // soft band at speed still reads as a sweep.
  property double lastMoveAt: 0
  property bool scrubRapid: false
  readonly property int wipeMs: scrubRapid ? 140 : 220
  readonly property real wipeSpread: scrubRapid ? 0.42 : 0.34

  // Everything that isn't the wallpaper. It goes the moment a choice is
  // committed, leaving the candidate's wallpaper and the real bar — which is
  // the desktop that is a moment away. Instant on open (the Behavior is armed
  // only while applying) so the picker doesn't fade in over itself.
  property real chromeOpacity: 1
  Behavior on chromeOpacity { enabled: root.applying; NumberAnimation { duration: root.motion(180); easing.type: Easing.OutQuad } }
  // Written by syncVideoMoving, which the slots call when their own motion
  // changes — a root binding cannot reach into a Repeater delegate.
  property bool videoMoving: false
  property bool previewsQuiet: false
  onVideoMovingChanged: {
    previewsQuiet = false
    if (videoMoving) previewQuietDelay.restart()
    else previewQuietDelay.stop()
  }
  Timer {
    id: previewQuietDelay
    interval: 1000
    onTriggered: root.previewsQuiet = root.videoMoving
  }
  property bool livePreview: true

  readonly property var selected: (selectedIndex >= 0 && selectedIndex < rows.length) ? rows[selectedIndex] : null
  readonly property string selectedBackground: Model.backgroundAt(selected, bgIndex)
  readonly property string selectedKey: Model.keyAt(selected, bgIndex)

  // Animated backgrounds. Playback begins while the wipe that revealed the
  // background is still running — it is not a dwell you wait out. That matters
  // most for an ARRIVE clip, whose still IS its final frame: wait, and you are
  // shown the ending before the animation starts from the beginning.
  //
  // Clips are held open per background rather than opened on arrival — see
  // videoSlots below, which is what lets the arm delay be skipped outright for a
  // clip already in a slot. The delay remains for the clip that is not: a
  // debounce sized to outlast key auto-repeat (~40 ms), far below wipeMs, so a
  // held arrow opens nothing and a deliberate landing on a cold clip still has
  // it moving by the time the wipe finishes.
  readonly property string selectedVideoKey: Model.videoKeyAt(selected, bgIndex)
  readonly property bool videoAvailable: selectedVideoKey !== "" && !applying && opened && viewReady && !reduceMotion
  property bool videoArmed: false
  readonly property int videoArmDelayMs: 120

  // One player per clip: the selected background, its two neighbours on the
  // background axis, and whichever clip is still fading out. This is what takes
  // the still out from between two animations.
  //
  // The old single player had to re-open on every move, and although the ~115 ms
  // open ran underneath the 120 ms arm delay rather than after it, the incoming
  // clip could still only *begin* once both had elapsed — by which time the
  // outgoing clip's 140 ms fade-out was over and the still underneath had the
  // screen to itself for about 100 ms. Keeping a player per clip means the one
  // you land on is already open, so arming can skip its debounce entirely
  // (`disarmVideo`) and the incoming fade-in runs against the outgoing fade-out
  // instead of after it.
  //
  // Keyed by video key, the way the wallpaper slots are keyed by image key, so a
  // slot already holding a wanted clip keeps its loaded player rather than
  // re-opening it. ±1 is the whole win: it covers a deliberate step either way,
  // and anything faster is suppressed by scrubRapid rather than preloaded for.
  readonly property int videoSlotCount: 4
  property var videoSlots: ["", "", "", ""]
  // The clip being handed away, kept slotted so it still has a frame to hold
  // while it fades. Without it a theme jump evicts the outgoing player, and a
  // torn-down VideoOutput is blank — a black hole exactly where the cross-fade
  // is supposed to be seamless.
  property string videoPrevKey: ""
  // The live key as stageVideo last staged it, so it can tell a real hand-off
  // from being called again about the same background.
  property string videoLiveKey: ""
  // Which panel each of those two belongs to: a clip is cut by the same seams
  // as its still, so the outgoing one leaves with its panel.
  property int videoPrevSeam: 0
  property int videoLiveSeam: 0
  // A hand-off is in flight, so the outgoing clip keeps the screen opaque under
  // the incoming one. Sized to outlast the longer of the wipe and the off-wipe
  // fade, plus the worst case where the incoming clip was cold and had to open
  // first; releasing early would put the still back exactly where it was.
  property bool videoHandoff: false
  // Deliberately NOT gated on viewReady or scrubRapid, unlike playback. Those
  // are moment-to-moment states and this decides whether a *player stays open*:
  // viewReady drops on every rebuild (filtering, a collection change, an index
  // refresh), and gating on it tore down all four players mid-session — the
  // clip you were watching lost its frame, and the next arrival paid for a cold
  // open even on a background that had been warm seconds earlier. Which clips
  // are slotted is what bounds this, not when they may open; scrubRapid is
  // handled in stageVideo, which simply declines to restage mid-burst.
  readonly property bool videoSlotsLoadable: opened && !reduceMotion && (!applying || exitClip > 0)
  // On Enter the clip stops where it is and dissolves into its still while the
  // seams open. Its player has to outlive that: closing it blanks the frame,
  // and the picture would jump to the still in full view.
  property real exitClip: 1
  // The palette follows the view, not the selection: halfway between two themes
  // every colour is halfway too, so the chrome turns with the slide and a held
  // arrow passes through the themes it crosses.
  property var seamThemes: ({})
  readonly property int seamFrom: Math.floor(seamPos)
  readonly property real seamBlend: seamPos - seamFrom
  readonly property var themeFrom: selected ? seamThemes[seamFrom] || selected : null
  readonly property var themeTo: selected ? seamThemes[seamFrom + 1] || selected : null
  function blend(from, to) {
    if (seamBlend === 0 || from === to) return from
    var a = Qt.color(from), b = Qt.color(to), t = seamBlend
    return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t)
  }
  function groundOf(theme) { return theme && theme.colors.background || "#101315" }
  function inkOf(theme) { return theme && theme.colors.foreground || "#cacccc" }
  function accentOf(theme) { return theme && theme.colors.accent || inkOf(theme) }
  function titleInkOf(theme) { return theme && theme.mode === "light" ? inkOf(theme) : "#ffffff" }
  readonly property color bg: blend(groundOf(themeFrom), groundOf(themeTo))
  readonly property color fg: blend(inkOf(themeFrom), inkOf(themeTo))
  readonly property color accent: blend(accentOf(themeFrom), accentOf(themeTo))
  readonly property color titleInk: blend(titleInkOf(themeFrom), titleInkOf(themeTo))
  // For anything drawn into a card's layer, which would otherwise be rendered
  // again on every frame of a slide, for every card in the strip.
  readonly property color cardGround: groundOf(selected)
  // A theme can also change where it stands, under a filter. The seams stay on
  // screen across that, so theirs blend over time instead of snapping.
  property color seamGround: bg
  property color seamAccent: accent
  Behavior on seamGround { enabled: root.viewReady && root.seamPos === root.seamTarget; ColorAnimation { duration: root.motion(200) } }
  Behavior on seamAccent { enabled: root.viewReady && root.seamPos === root.seamTarget; ColorAnimation { duration: root.motion(200) } }

  // The wallpaper at each position, by cache key. Seven fixed items take turns
  // around the view, not the selection, which can be panels ahead: the one at
  // position v keeps it, image and all, until the view has moved past, and is
  // then handed the next position coming in from the other side. Four can be on
  // screen mid-move; the rest are a head start for their thumbs.
  readonly property int panelCount: 7
  readonly property int seamBase: Math.round(seamPos)
  property var seamKeys: ({})
  function panelOf(seam) { return Model.wrap(seam, panelCount) }
  function seamOf(index) { return Model.poolSeam(index, seamBase, panelCount) }

  // Metrics are frozen per open. A candidate's shell.toml may carry a spacing
  // scale or font sizes; the live preview applies them and the shell around
  // the picker re-lays out — that is the honest preview of apply — but the
  // picker's own geometry must not jump under the cursor while scrubbing.
  // Colours and the font family stay live, so it still looks like the theme.
  property real metricScale: 1
  property var fz: ({ caption: 10, body: 12, subtitle: 13, title: 14, heading: 16 })
  function freezeMetrics() {
    var m = Number(Style.effectiveSpacingScale)
    metricScale = m > 0 ? m : 1
    samplePx = Math.max(1, Math.round(Style.fontBaseSize))
    fz = { caption: root.fz.caption, body: root.fz.body, subtitle: root.fz.subtitle, title: root.fz.title, heading: root.fz.heading }
  }
  function sp(px) { var n = px * metricScale; return n <= 0 ? 0 : Math.max(1, Math.round(n)) }

  // One shear for the whole overlay. Every parallelogram on screen — the theme
  // cards, the background cards, the sample panels, the gate — leans by this
  // fraction of its own height, so every slanted edge is parallel to every
  // other one and nothing can read as pointing the other way. Anything that
  // instead took a fixed offset, or turned the shape to follow its own strip's
  // axis, ends up raking against its neighbours: a shear leaves horizontals
  // horizontal, and only the vertical edges move.
  readonly property real rake: 0.19

  // Reading content scales with the screen above a 1440-wide baseline, so a
  // 13" laptop keeps Style's sizes and a 4K desk doesn't get 13 px samples.
  readonly property real k: panel.width > 0 ? Math.max(1, Math.min(1.8, panel.width / 1440)) : 1
  readonly property int metaPx: Math.round(root.fz.body * k)
  // Native shell text size, captured on open. No presentation enlargement,
  // and no resizing as candidate themes retint the shell while browsing.
  property int samplePx: 12

  // Stage copies are made at the largest monitor's physical size, measured by
  // index.sh. The shell never decodes a theme's own file; everything it shows
  // is a derivative from our cache.
  property int stageW: 2560
  property int stageH: 1440

  function scriptPath(name) { return Qt.resolvedUrl(name).toString().replace(/^file:\/\//, "") }

  // ---------------------------------------------------------------- lifecycle

  function open(payloadJson) {
    var args = {}
    try { args = JSON.parse(payloadJson || "{}") || {} } catch (e) { args = {} }
    pickDir = String(args.dir || "")
    cancelExit()
    resetCollectionTransition()
    applying = false
    applyTarget = ""
    chromeOpacity = 1
    previewsQuiet = false
    blackout = 0
    exitClip = 1
    liftPending = false
    introSeen = false
    introWaiting = false
    scrubQuick = false
    scrubRapid = false   // a stale burst flag would suppress the first clip load
    // Nothing carries across opens: the clip slots are re-filled by the landing's own
    // stageVideo, and a key left over from last time would hold a player open
    // for a background this open may never reach.
    videoSlots = ["", "", "", ""]
    videoPrevKey = ""
    videoLiveKey = ""
    videoMoving = false
    videoHandoff = false
    videoHandoffHold.stop()
    viewReady = false
    landing = true       // the first wallpaper of this open is a cut, not a fade
    restSeams()
    settleBackground()
    seamOpen = 1
    stage.opacity = 0
    freezeMetrics()
    searching = false
    filterText = ""
    showHidden = false
    openingIndexReady = false
    openingFavoritesSettled = false
    // Use cached state for the first frame, then reconcile both async reads.
    favoritesOnly = preferences.favorites.indexOf(currentTheme) !== -1
    curatedThemes = Model.curate(themes, preferences, false, showHidden)
    curationMessage = ""
    readPreferences()
    opened = true
    // Land on the current theme from the previous open's index before asking
    // for a fresh one. selectedIndex survives close(), and indexProc is async,
    // so without this the overlay paints the last session's highlight until
    // index.sh returns — long enough to read as "it opened on the wrong
    // theme", and long enough for that stale selection to start playing its
    // clip. Runs after `opened` so the dwell arms against the real landing.
    if (themes.length) rebuild(true)
    if (themes.length) selectionProc.running = true
    else indexProc.running = true
    openingDeadline.restart()
    openingPoll.start()
    Qt.callLater(function() { keys.forceActiveFocus() })
  }

  function close() {
    resetCollectionTransition()
    if (!applying && livePreview) revertPreview()
    if (pickDir && !applying) finishPick("")
    cancelExit()
    opened = false
    openingPoll.stop()
    openingDeadline.stop()
    viewReady = false
  }

  function dismiss() {
    if (shell && manifest) shell.hide(manifest.id)
    else close()
  }

  // ---------------------------------------------------------------- index

  // index.sh bounds its own output (8 MB, refused rather than truncated), so
  // this collector never holds more than that.
  Process {
    id: indexProc
    command: [root.scriptPath("index.sh"), "--cached"]
    onExited: { if (!refreshProc.running) refreshProc.running = true }
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.loadIndex(text) }
  }

  Process {
    id: selectionProc
    command: [root.scriptPath("index.sh"), "--selection"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var state
        try { state = JSON.parse(text) } catch (e) { indexProc.running = true; return }
        var theme = Model.findByName(root.themes, state.currentTheme)
        if (!theme || (state.currentBackground && Model.backgroundIndexOf(theme, state.currentBackground) < 0)) {
          if (!refreshProc.running) refreshProc.running = true
          return
        }
        root.currentTheme = state.currentTheme
        root.currentBackground = state.currentBackground
        root.openingIndexReady = true
        root.settleOpeningFavorites()
        root.curatedThemes = Model.curate(root.themes, root.preferences, false, root.showHidden)
        root.rebuild(true)
        if (!refreshProc.running) refreshProc.running = true
      }
    }
  }

  Process {
    id: refreshProc
    command: [root.scriptPath("index.sh")]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.loadIndex(text, true) }
  }

  // Keep the desktop visible until both lists and the full-size still are in
  // place. Only the opening acknowledgement is visible during preparation.
  Timer {
    id: openingPoll
    interval: 16
    repeat: true
    onTriggered: root.revealOpening(false)
  }
  Timer { id: openingDeadline; interval: 5000; onTriggered: root.revealOpening(true) }
  function revealOpening(fallback) {
    if (!opened || viewReady) return
    var item = wallpapers.itemAt(panelOf(seamTarget))
    if (!fallback && (!openingIndexReady || !preferencesReady || rebuilding
        || (selectedKey && (!item || item.key !== selectedKey || !item.fullReady)))) return
    strip.forceLayout()
    bgStrip.forceLayout()
    if (selectedIndex >= 0) strip.positionViewAtIndex(selectedIndex, ListView.Center)
    if (bgIndex >= 0) bgStrip.positionViewAtIndex(bgIndex, ListView.Beginning)
    Qt.callLater(function() {
      if (!root.opened) return
      stage.opacity = 1
      root.viewReady = true
      root.landing = false
      seamsIn.restart()
      openingPoll.stop()
      openingDeadline.stop()
    })
  }

  function readPreferences() {
    if (preferencesProc.running) return
    preferencesReady = false
    preferencesProc.nextUndo = undoHide
    preferencesProc.successMessage = ""
    preferencesProc.command = ["python3", scriptPath("preferences.py"), "read"]
    preferencesProc.running = true
  }

  Process {
    id: preferencesProc
    property var nextUndo: null
    property string successMessage: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (!text) return
        try {
          var next = JSON.parse(text)
          var command = preferencesProc.command
          var favorite = command[2] === "favorite"
          if (favorite) { root.favoritePulseOn = command[4] === "true"; root.favoritePulse = command[3] }
          root.preferences = next
          root.favoritePulse = ""
          root.preferencesReady = true
          var landed = root.settleOpeningFavorites()
          root.curatedThemes = Model.curate(root.themes, root.preferences, false, root.showHidden)
          root.undoHide = preferencesProc.nextUndo
          root.curationMessage = preferencesProc.successMessage
          if (favorite && root.favoritesOnly && !root.filterText) root.transitionCollection()
          // A star anywhere else changes no row's membership or order (search
          // spans the whole collection), so there is nothing to rebuild.
          else if (!favorite || landed) { root.scrubQuick = true; root.rebuild(landed) }
        } catch (e) { root.curationMessage = "Could not read saved choices" }
      }
    }
    onExited: function(exitCode, exitStatus) {
      if (exitCode !== 0) root.curationMessage = "Could not save or read choices; preferences left unchanged"
    }
  }

  function saveChoice(action, name, value, background, undo, message) {
    if (!preferencesReady || preferencesProc.running) return
    var args = ["python3", scriptPath("preferences.py"), action, name, value ? "true" : "false"]
    if (action === "hidden") args.push(background)
    preferencesProc.nextUndo = undo
    preferencesProc.successMessage = message
    preferencesProc.command = args
    preferencesProc.running = true
  }

  function toggleFavorite() {
    if (!selected) return
    saveChoice("favorite", selected.name, !selectedFavorite, "", undoHide, "")
  }

  function toggleBackgroundHidden() {
    if (!selected || !selected.backgrounds.length) return
    var hidden = backgroundHidden
    var original = Model.findByName(themes, selected.name)
    var visibleCount = original.backgrounds.filter(function(path) {
      return !Model.isHidden(root.preferences, original.name, path)
    }).length
    if (!hidden && visibleCount <= 1) {
      curationMessage = "Keep one background visible for this theme"
      return
    }
    var key = Model.backgroundId(selectedBackground)
    saveChoice("hidden", selected.name, !hidden, key,
               hidden ? null : {name: selected.name, key: key},
               "")
  }

  function restoreLastHidden() {
    if (undoHide) saveChoice("hidden", undoHide.name, false, undoHide.key, null, "")
  }

  function curationStatus() { return JSON.stringify({available: true, ready: preferencesReady, favorites: preferences.favorites.length, viewReady: viewReady}) }

  // Side-effect-free. Where the last exit got to in waiting for a desktop intro.
  function seamStatus() {
    var keys = []
    for (var i = 0; i < panelCount; i++) keys.push(seamOf(i) + ":" + (seamKeys[seamOf(i)] || "").slice(0, 8))
    return JSON.stringify({target: seamTarget, pos: seamPos, rest: seamRest, open: seamOpen, wiping: wiping, panels: keys})
  }
  function introStatus() { return JSON.stringify({seen: introSeen, waiting: introWaiting}) }

  // Side-effect-free, like curationStatus. Whether a clip plays inside the wipe
  // or after it is not visible in any log, and the difference is one frame of
  // arming state — so it has to be inspectable from outside while the picker is
  // open, or the only way to check a change here is to trust your eyes.
  function videoStatus() {
    var out = []
    for (var i = 0; i < videoSlotCount; i++) {
      var c = videoStages.itemAt(i), l = c ? c.loader : null
      var key = videoSlots[i]
      out.push({
        key: key ? key.slice(0, 8) : "",
        live: key !== "" && key === selectedVideoKey,
        open: !!(l && l.status === Loader.Ready && l.item && l.item.active),
        loaded: !!(l && l.status === Loader.Ready && l.item && l.item.loaded),
        showing: !!(l && l.status === Loader.Ready && l.item && l.item.showing),
        framed: !!(l && l.status === Loader.Ready && l.item && l.item.framed),
        opacity: l ? Math.round(l.opacity * 100) / 100 : 0
      })
    }
    return JSON.stringify({
      armed: videoArmed, moving: videoMoving, rapid: scrubRapid,
      wiping: wiping, handoff: videoHandoff, ready: viewReady,
      rebuilding: rebuilding, sel: !!selected,
      live: selectedVideoKey.slice(0, 8),
      prev: videoPrevKey.slice(0, 8), slots: out
    })
  }

  function recurate() {
    curatedThemes = Model.curate(themes, preferences, false, showHidden)
    transitionCollection()
  }

  function resetCollectionTransition() {
    collectionOut.stop()
    collectionIn.stop()
    collectionOpacity = 1
    collectionOffset = 0
  }

  function transitionCollection() {
    scrubQuick = true
    if (!opened || applying) { rebuild(false); return }
    collectionIn.stop()
    collectionOut.restart()
  }

  // The model is replaced only while the cards are invisible. Keep the gate
  // stationary and let the existing wallpaper transition handle a new theme.
  SequentialAnimation {
    id: collectionOut
    NumberAnimation { target: root; property: "collectionOpacity"; to: 0; duration: root.motion(90); easing.type: Easing.InQuad }
    ScriptAction {
      script: {
        root.rebuild(false, true)
        root.collectionOffset = root.sp(6)
        // rebuild queues centering first; reveal only after that settles.
        Qt.callLater(function() {
          if (root.opened && !root.applying && !collectionOut.running && root.collectionOpacity === 0)
            collectionIn.restart()
        })
      }
    }
  }
  ParallelAnimation {
    id: collectionIn
    NumberAnimation { target: root; property: "collectionOpacity"; to: 1; duration: root.motion(190); easing.type: Easing.OutCubic }
    NumberAnimation { target: root; property: "collectionOffset"; to: 0; duration: root.motion(190); easing.type: Easing.OutCubic }
  }

  function settleOpeningFavorites() {
    if (openingFavoritesSettled || !openingIndexReady || !preferencesReady) return false
    openingFavoritesSettled = true
    favoritesOnly = preferences.favorites.indexOf(currentTheme) !== -1
    return true
  }

  function toggleFavoritesOnly() {
    if (searching) return
    // A deliberate toggle wins over a late index/preferences response.
    openingFavoritesSettled = true
    favoritesOnly = !favoritesOnly
    recurate()
  }
  function toggleShowHidden() { showHidden = !showHidden; recurate() }

  Process {
    id: thumbsProc
    command: [root.scriptPath("thumbs.sh")]
    onExited: root.cacheGen += 1
  }
  // Derivatives land while thumbs.sh runs; tick so images that were missing retry.
  Timer { running: thumbsProc.running; interval: 2000; repeat: true; onTriggered: root.cacheGen += 1 }

  function loadIndex(raw, refresh) {
    if (!raw) return
    var parsed
    try { parsed = JSON.parse(raw) } catch (e) { console.warn("swatch: index parse failed:", e); return }
    var changed = raw !== loadedIndex
    loadedIndex = raw
    thumbsDir = String(parsed.thumbsDir || "")
    var w = Number(parsed.stageW), h = Number(parsed.stageH)
    if (w >= 320 && w <= 7680 && h >= 200 && h <= 4320) { stageW = Math.round(w); stageH = Math.round(h) }
    currentTheme = parsed.currentTheme || ""
    currentBackground = parsed.currentBackground || ""
    if (changed) themes = parsed.themes || []
    openingIndexReady = true
    settleOpeningFavorites()
    curatedThemes = Model.curate(themes, preferences, false, showHidden)
    rebuild(!refresh || !opened || !viewReady)
    stageBackground()
    if (!thumbsProc.running) thumbsProc.running = true
  }

  // Re-derive rows and, on first load per open, land on the current theme and
  // its current background so the first frame is the desktop you already have.
  function rebuild(landOnCurrent, transitioning) {
    if (!transitioning) resetCollectionTransition()
    rebuilding = true
    var keep = selected ? selected.name : ""
    var keepBackground = selectedBackground
    var keepBgIndex = bgIndex
    rows = Model.browse(curatedThemes, filterText, "all", favoritesOnly)
    var target = landOnCurrent && currentTheme ? currentTheme : keep
    var i = Model.indexOf(rows, target)
    if (i === -1) i = rows.length ? 0 : -1
    selectedIndex = i
    if (landOnCurrent) {
      var t = rows[i]
      var bi = Model.backgroundIndexOf(t, currentBackground)
      bgIndex = bi === -1 ? 0 : bi
    } else {
      var nextTheme = rows[i]
      var sameTheme = !!nextTheme && keep === nextTheme.name
      var nextBackground = sameTheme ? Model.backgroundIndexOf(nextTheme, keepBackground) : -1
      // A background that left the list — hidden, most often — hands its
      // place to the one that slid up into it, as a deleted row does, rather
      // than sending the strip back to the top.
      if (nextBackground === -1 && sameTheme) nextBackground = Model.clamp(keepBgIndex, (nextTheme.backgrounds || []).length)
      bgIndex = nextBackground === -1 ? 0 : nextBackground
    }
    // A strip whose model did reset is back on its first item by now, and an
    // index that came out numerically unchanged won't re-fire the binding
    // that would move it. Put both back before the frame renders; waiting for
    // the callLater below shows a frame of the wrong cards.
    strip.currentIndex = selectedIndex
    bgStrip.currentIndex = bgIndex
    Qt.callLater(function() {
      strip.forceLayout()
      bgStrip.forceLayout()
      if (selectedIndex >= 0) strip.positionViewAtIndex(selectedIndex, ListView.Center)
      if (!viewReady && bgIndex >= 0) bgStrip.positionViewAtIndex(bgIndex, ListView.Beginning)
      rebuilding = false
      stageBackground()
      // The clip slots decline to restage while rebuilding, so the rebuild has
      // to hand back to them on the way out — otherwise a selection that moved
      // during one leaves them holding the previous theme's clips, or nothing at
      // all on the rebuild an open starts with.
      stageVideo()
    })
  }

  // ---------------------------------------------------------------- navigation

  // Every move is classified here: which strip, which way, and whether it is a
  // deliberate press or one of a burst.
  function noteMove(axis, dir) {
    var now = Date.now()
    scrubRapid = (now - lastMoveAt) < 420
    lastMoveAt = now
    scrubAxis = axis
    scrubDir = dir
    scrubQuick = scrubRapid
    disarmVideo()
  }

  // Any movement kills the clip immediately. Letting it run under a wipe would
  // put motion behind the mask that the wipe is trying to reveal past.
  //
  // The condition is spelled out rather than reading videoAvailable, and that
  // is not a style choice. This runs from onSelectedVideoKeyChanged, where the
  // key itself is already current but every binding *derived* from it — which
  // videoAvailable is — has not been re-evaluated yet. Reading it here gets
  // the previous value, so arming would be inverted: a background that has a
  // clip would see the old `false` and never start the timer, while one that
  // does not would see the old `true` and start a useless one. The raw
  // properties are all current.
  function disarmVideo() {
    previewsQuiet = false
    previewQuietDelay.stop()
    videoArmed = false
    videoArm.stop()
    if (selecting || selectedVideoKey === "" || applying || !opened) return
    // Already open in its own slot: arm on this frame, so the clip plays against
    // the outgoing one rather than after it. The debounce below exists to absorb
    // an open, and a preloaded clip is not paying for one — waiting out 120 ms
    // here is what let the still through between two animations.
    if (!scrubRapid && videoSlotReady(selectedVideoKey)) videoArmed = true
    else videoArm.restart()
  }

  Timer {
    id: videoArm
    interval: root.videoArmDelayMs
    onTriggered: {
      // This timer only fires once movement has stopped — every move restarts
      // it — so reaching here is the definition of the burst being over.
      // scrubRapid records that the *last* move was part of one, and nothing
      // else ever clears it, so leaving it set would keep videoSlotsLoadable
      // false for the rest of the session: clips would play on the background
      // you opened onto and never on one you scrubbed to.
      scrubRapid = false
      if (root.videoAvailable) root.videoArmed = true
      // Clearing the burst flag is what lets the slots open at all, so the
      // neighbours have to be restaged once movement has actually stopped —
      // otherwise nothing preloads until the *next* move and every landing
      // after a fast scrub pays for its own open.
      stageVideo()
    }
  }

  // Every route to a different background ends here, not just the arrow keys:
  // filtering and the landing on open change the selection without going
  // through noteMove, and each of those should re-start the dwell too.
  // Slots are restaged before arming, so videoSlotReady sees the new key's slot
  // and not the one it is replacing. stageVideo owns the hand-off bookkeeping.
  onSelectedVideoKeyChanged: {
    stageVideo()
    disarmVideo()
  }

  // The neighbours depend on bgIndex, not only on the live key: stepping between
  // two still-only backgrounds never changes selectedVideoKey, so without this
  // the preloads would go stale and the next clip you reach would pay for its
  // own open again.
  onBgIndexChanged: {
    // rebuild() assigns bgStrip.currentIndex, which drops its binding; this
    // carries it from then on, as onSelectedIndexChanged does for the themes.
    bgStrip.currentIndex = bgIndex
    if (opened) stageVideo()
  }

  // Also arm when availability itself flips — reopening on the background you
  // left on does not change selectedVideoKey, so the key handler never runs and
  // nothing would ever start the timer. That is the whole reason a clip played
  // on a fresh scrub but never on a reopen.
  onVideoAvailableChanged: disarmVideo()

  // The exit owns the screen from the moment Enter is pressed. A clip still
  // running under the defocus would be motion inside the blur, and the lift
  // resolves back to a still desktop that has no video in it.
  // The hold goes too: a clip pinned opaque over its successor would still be
  // on screen when the defocus starts, which is the one thing this handler is
  // here to prevent.
  onApplyingChanged: if (applying) {
    videoArmed = false
    videoArm.stop()
    videoHandoff = false
    videoHandoffHold.stop()
  }

  function beginSearch() {
    searching = true
    keys.forceActiveFocus()
  }

  function endSearch() {
    searching = false
    setFilter("")
  }

  function setFilter(text) { scrubQuick = true; filterText = text; rebuild(false) }

  // Single steps wrap around the ends; page jumps and Home/End clamp.
  function move(delta, wrap) {
    if (!rows.length) return
    var next = wrap ? Model.wrap(selectedIndex + delta, rows.length) : Model.clamp(selectedIndex + delta, rows.length)
    if (next === selectedIndex) return
    var dir = delta < 0 ? -1 : 1
    noteMove("theme", dir)
    selectTheme(next, dir)
  }

  function jumpTo(index) {
    if (!rows.length) return
    var next = Model.clamp(index, rows.length)
    if (next === selectedIndex) return
    var dir = next < selectedIndex ? -1 : 1
    noteMove("theme", dir)
    selectTheme(next, dir)
  }

  // A theme change is two assignments, and between them selectedKey is the new
  // theme at the old bgIndex — clamped, so its last background. Left to the
  // change handlers that key is staged as if it were selected: a screen-size
  // decode nobody sees, which evicts the first background preloaded for
  // exactly this move. Hold the handlers off until both have landed.
  property bool selecting: false
  function selectTheme(index, dir) {
    if (index === selectedIndex) return
    if (!dir) { dir = index < selectedIndex ? -1 : 1; noteMove("theme", dir) }   // a click or a flick
    selecting = true
    selectedIndex = index
    bgIndex = 0
    selecting = false
    if (!opened) return
    slideSeams(dir)
    stageBackground()
    stageVideo()
    disarmVideo()
  }

  // The next background is not loaded ahead, so a lone step fetches its
  // screen-size still at once. One that follows within the settle time is a held
  // key passing through: thumbs only, until it stops.
  property bool bgHurry: false
  Timer { id: bgSettle; interval: 90; onTriggered: root.bgHurry = false }
  function settleBackground() { bgSettle.stop(); bgHurry = false }

  function moveBackground(delta) {
    var t = selected
    if (!t || !t.backgrounds || t.backgrounds.length < 2) return
    noteMove("bg", delta < 0 ? -1 : 1)
    bgHurry = bgSettle.running
    bgSettle.restart()
    bgIndex = (bgIndex + delta + t.backgrounds.length) % t.backgrounds.length
  }

  // A touchpad or a fine wheel reports a notch in many small turns.
  property int wheelRest: 0
  function wheeled(event, themes) {
    event.accepted = true
    if (applying || !viewReady) return
    var d = event.angleDelta
    var turn = Model.wheel(wheelRest, themes && Math.abs(d.x) > Math.abs(d.y) ? d.x : d.y)
    wheelRest = turn.rest
    for (var i = 0; i < Math.abs(turn.steps); i++) {
      if (themes) move(turn.steps < 0 ? -1 : 1, true)
      else moveBackground(turn.steps < 0 ? -1 : 1)
    }
  }

  onSelectedIndexChanged: {
    if (!opened) return
    previewDebounce.restart()
    strip.currentIndex = selectedIndex
  }

  // ---------------------------------------------------------------- wallpaper

  onSelectedKeyChanged: if (opened) stageBackground()

  // Hand each position its theme and key: the selection at the target, and the themes
  // around it by their first background. The strip wraps, so the slivers do.
  // Positions the view has yet to leave keep what they show, whatever the
  // selection is by now; seamRun calls back here once it has caught up.
  function stageBackground() {
    if (selecting || !selected) return
    var n = rows.length
    seamThemes = Model.stagePlaces(seamThemes, seamPos, seamTarget, (panelCount - 1) / 2, function(d) {
      return d === 0 ? selected : rows[Model.wrap(selectedIndex + d, n)]
    })
    seamKeys = Model.stagePlaces(seamKeys, seamPos, seamTarget, (panelCount - 1) / 2, function(d) {
      if (d === 0) return selectedKey
      return n > 1 ? Model.keyAt(rows[Model.wrap(selectedIndex + d, n)], 0) : ""
    })
  }

  // ------------------------------------------------------------------- clips

  // Assign the wanted clips into slots, preserving any slot that already holds
  // one: that preservation is the entire mechanism, since a kept slot keeps its
  // open player. Priority order matters only when there are more wanted clips
  // than slots, which ±1 plus the outgoing one cannot exceed.
  function stageVideo() {
    // Nothing to stage is not the same as nothing wanted. A rebuild empties
    // `rows` for a frame, so `selected` goes null and this used to clear every
    // slot — killing the player whose frame was still on screen and making the
    // theme you were already on reload from cold. Hold what we have instead.
    if (rebuilding || selecting || !selected) return
    // Mid-burst, likewise: the slots a held arrow would want change with every
    // background it crosses, so restaging would thrash four players for clips
    // nobody sees. Freezing them also leaves the outgoing clip its frame. The
    // arm timer restages once movement stops.
    if (scrubRapid) return
    var t = selected
    var n = t && t.backgrounds ? t.backgrounds.length : 0
    // Derived from bgIndex here rather than read off selectedVideoKey, because
    // this is called from onBgIndexChanged too and the two handlers can run in
    // either order: reading the derived key would get the previous one, stage
    // the new background's *neighbours* around the old live clip, and evict the
    // very preload this exists to keep. Recomputing from raw properties makes
    // both entry points produce the same answer whichever runs first.
    var liveKey = Model.videoKeyAt(t, bgIndex)
    // Track the hand-off here as well, for the same reason: doing it in the key
    // handler meant a later stageVideo saw prev already advanced to the new key
    // and dropped the outgoing clip's player while it was still fading.
    if (liveKey !== videoLiveKey) {
      videoPrevKey = videoLiveKey
      videoPrevSeam = videoLiveSeam
      videoLiveKey = liveKey
      // Only a real hand-off between two clips needs the hold. Arriving from a
      // still-only background has nothing to hold, and leaving for one should
      // let the outgoing clip go rather than pinning it over its successor.
      // Between themes it holds regardless: it is in a panel of its own, and
      // dropping it would cut to the still while that panel is still closing.
      if (videoPrevKey !== "" && (liveKey !== "" || videoPrevSeam !== seamTarget)) {
        videoHandoff = true
        videoHandoffHold.restart()
      } else {
        videoHandoff = false
        videoHandoffHold.stop()
      }
    }
    videoLiveSeam = seamTarget
    var want = []
    function add(k) { if (k && want.indexOf(k) === -1) want.push(k) }
    add(liveKey)
    add(videoPrevKey)
    if (n > 0) {
      add(Model.videoKeyAt(t, Model.wrap(bgIndex + 1, n)))
      add(Model.videoKeyAt(t, Model.wrap(bgIndex - 1, n)))
    }
    var s = videoSlots.slice(), i
    for (i = 0; i < s.length; i++) if (want.indexOf(s[i]) === -1) s[i] = ""
    for (var w = 0; w < want.length; w++) {
      if (s.indexOf(want[w]) !== -1) continue
      var free = s.indexOf("")
      if (free === -1) break
      s[free] = want[w]
    }
    videoSlots = s
  }

  Timer {
    id: videoHandoffHold
    interval: 340
    onTriggered: root.videoHandoff = false
  }

  // videoMoving is an OR across the slots. A root binding cannot depend on a
  // delegate's property, so each slot reports its own change in instead.
  function syncVideoMoving() {
    var any = false
    for (var i = 0; i < videoSlotCount; i++) {
      var c = videoStages.itemAt(i), l = c ? c.loader : null
      if (l && l.motion) { any = true; break }
    }
    videoMoving = any
  }

  // Whether the clip for `key` is open and could start on the next frame. Reads
  // the raw slot array and the item directly, never a derived binding: this is
  // called from onSelectedVideoKeyChanged, where anything derived from the key
  // is still one step behind — the trap that cost three rounds of this feature.
  function videoSlotReady(key) {
    if (!key) return false
    for (var i = 0; i < videoSlotCount; i++) {
      if (videoSlots[i] !== key) continue
      var c = videoStages.itemAt(i), l = c ? c.loader : null
      return !!(l && l.status === Loader.Ready && l.item && l.item.loaded)
    }
    return false
  }

  // ---------------------------------------------------------------- preview

  Timer { id: previewDebounce; interval: 120; onTriggered: root.previewSelected() }

  function previewSelected() {
    var t = selected
    if (!t || !livePreview || !opened || !viewReady) return
    applyPalette(t.colorsToml, t.shellToml)
  }

  function revertPreview() {
    var t = Model.findByName(themes, currentTheme)
    if (t) applyPalette(t.colorsToml, t.shellToml)
  }

  // The cheap half of omarchy-theme-set (what `shell applyTheme` IPC does),
  // without the subprocess. Bar, menus, notifications, and this overlay follow.
  function applyPalette(colors, shellToml) {
    Commons.Color.loadColors(colors || "")
    Commons.Color.loadShell(shellToml || "")
    Style.scheduleRefresh()
  }

  // ---------------------------------------------------------------- apply

  function apply() {
    var t = selected
    if (!t || applying) return
    resetCollectionTransition()
    applying = true
    introSeen = false
    introWaiting = false
    chromeOpacity = 0
    if (pickDir) { finishPick(t.name); dismiss(); return }

    // argv only, through apply.sh — nothing is composed into a shell string.
    // The background is always named: apply.sh pins it so omarchy-theme-set
    // cannot cycle to the next one, which is not what the picker was showing.
    var bg = t.backgrounds && t.backgrounds.length ? selectedBackground : ""
    var args = [scriptPath("apply.sh"), t.name]
    if (bg) args.push(bg)
    applyTarget = bg
    Quickshell.execDetached(args)

    // apply.sh leaves the desktop alone when the theme and background are the
    // ones already showing, and the link may name a staged copy that never
    // matches the source path, so there is nothing to wait for.
    var unchanged = bg && t.name === currentTheme
      && Model.backgroundIndexOf(t, bg) === Model.backgroundIndexOf(t, currentBackground)

    dropUnderstudy()
    if (bg && !unchanged) { underKey = selectedKey; underDeadline.restart() }
    // Committed mid-scrub, the choice may still be on its thumb.
    seamSettle.stop()
    seamRest = seamTarget
    settleBackground()
    seamsIn.stop()
    seamsOut.restart()
    clipOut.restart()
    if (bg && !unchanged) { landPoll.restart(); landDeadline.restart() }
    else landed()   // no background to change; nothing to wait for
  }

  // apply.sh moves the current-background link once the shell already shows
  // our choice, so the link resolving to it is the go signal —
  // unless an intro is pending, which outranks it (see introSeen).
  // Nothing else about the swap is observable from out here — the decode and
  // the shell's own reveal both finish unseen, under a cover that already looks
  // like the result. We lift on the signal, not on a guess.

  Timer { id: landPoll; interval: 100; repeat: true; onTriggered: if (!landProc.running) landProc.running = true }
  Timer { id: landDeadline; interval: 3000; onTriggered: root.landed() }

  Process {
    id: landProc
    command: [root.scriptPath("land.sh"), root.applyTarget]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.checkLanded(text) }
  }

  // What the desktop's link points at and what we asked for, both
  // canonicalised — so this compares destinations, not how either path happened
  // to be spelled — then the intro status. A pending intro swaps the 3 s
  // deadline for a longer one and keeps the poll running until it is over.
  function checkLanded(text) {
    if (!applying) return
    var lines = String(text || "").split("\n")
    if (lines.length < 3) return
    var pending = lines[2] === "pending"
    if (pending) {
      if (!introSeen) { introSeen = true; dropUnderstudy(); toBlack.restart() }
      if (!introWaiting) { introWaiting = true; landDeadline.stop(); introDeadline.restart() }
      return
    }
    if (lines[0] === lines[1] || introWaiting) landed()
  }

  function landed() {
    landPoll.stop()
    landDeadline.stop()
    introDeadline.stop()
    introWaiting = false
    requestLift()
  }

  // The shell's own fallback reveals after 10 s; ours gets out of the way first.
  Timer { id: introDeadline; interval: 8000; onTriggered: root.landed() }

  // The lift can be asked for before the seams are out — a background that was
  // already current answers at once — so it queues behind them.
  function requestLift() {
    if (!applying || liftUp.running) return
    if (exitBusy()) { liftPending = true; return }
    liftUp.restart()
  }
  function exitBusy() { return seamsOut.running || seamPos !== seamTarget || toBlack.running || (underKey !== "" && !underReady) }
  function liftIfPending() {
    if (!liftPending || exitBusy()) return
    liftPending = false
    liftUp.restart()
  }

  function cancelExit() {
    landPoll.stop(); landDeadline.stop(); introDeadline.stop()
    seamsIn.stop(); seamsOut.stop(); toBlack.stop(); liftUp.stop(); clipOut.stop()
    liftPending = false
  }

  NumberAnimation { id: seamsOut; target: root; property: "seamOpen"; to: 1; duration: root.motion(420); easing.type: Easing.InOutCubic; onFinished: root.liftIfPending() }
  NumberAnimation { id: clipOut; target: root; property: "exitClip"; to: 0; duration: root.motion(360); easing.type: Easing.InOutQuad }
  NumberAnimation { id: toBlack; target: root; property: "blackout"; to: 1; duration: root.motion(260); easing.type: Easing.InQuad; onFinished: root.liftIfPending() }

  SequentialAnimation {
    id: liftUp
    PauseAnimation { duration: root.holdFloorMs }
    // After an intro the stage goes first: its still is the clip's last frame,
    // not what is on screen, and only the black may clear over a moving clip.
    ScriptAction { script: if (root.introSeen) stage.opacity = 0 }
    NumberAnimation { target: root; property: "blackout"; to: 0; duration: root.motion(root.introSeen ? 300 : 0); easing.type: Easing.OutQuad }
    // The understudy below is the same picture, so all this fades in is the bar
    // and the windows.
    NumberAnimation { target: stage; property: "opacity"; to: 0; duration: root.motion(220) }
    onFinished: { if (root.underKey) underHold.restart(); root.dismiss() }
  }

  // Once a clip has been playing for a moment, have the desktop's player ready
  // for the same one. One at a time; whatever is selected when it returns is next.
  readonly property string warmTarget: videoArmed && !pickDir ? selectedBackground : ""
  onWarmTargetChanged: if (warmTarget) warmDelay.restart(); else warmDelay.stop()
  Timer {
    id: warmDelay
    interval: 250
    onTriggered: if (!warmProc.running) {
      warmProc.background = root.warmTarget
      warmProc.running = true
    }
  }
  Process {
    id: warmProc
    property string background: ""
    command: [root.scriptPath("apply.sh"), "--warm", background]
    onExited: if (root.warmTarget && root.warmTarget !== background) warmDelay.restart()
  }

  // Answer pick.sh: the selection (empty on cancel) and the done marker.
  function finishPick(name) {
    if (!pickDir) return
    Quickshell.execDetached([scriptPath("apply.sh"), "--pick", pickDir, name])
    pickDir = ""
  }

  // ---------------------------------------------------------------- images

  // Every image the overlay shows is a derivative in our cache. One that is
  // not there yet fails to load and is retried on the next cache tick; a load
  // that succeeded is never disturbed. Declarative, so the source binding
  // survives the retry.
  // The gap a card's star leaves before the name — the width of the space that
  // used to follow it in one string. A monospace space is not a proportional one.
  TextMetrics { id: captionSpace; font.family: Style.fontFamily; font.pixelSize: root.fz.caption; text: " " }

  component CacheImage: Image {
    property string path: ""
    property int failedAt: -1
    source: path && failedAt !== root.cacheGen ? Util.fileUrl(path) : ""
    fillMode: Image.PreserveAspectCrop
    asynchronous: true
    smooth: true
    onPathChanged: failedAt = -1
    onStatusChanged: if (status === Image.Error) failedAt = root.cacheGen
  }

  // Shows its children only between two seams, x0 and x1 at mid-height, each
  // leaning by the rake. The frame is sheared and its contents sheared back, so
  // the cut slants and the picture does not move, stretch or lean: children lay
  // out in the parent's own coordinates, moved by `shift`. No layer, so a panel
  // costs no render target. A slanted clip has no antialiasing; the seam band covers the edge.
  component SeamClip: Item {
    id: seamClip
    property real x0: 0
    property real x1: 0
    property real shift: 0
    readonly property real lean: root.rake * height / 2
    default property alias contents: seamInner.data
    x: x0
    width: Math.max(0, x1 - x0)
    height: parent ? parent.height : 0
    clip: true
    transform: Matrix4x4 { matrix: Qt.matrix4x4(1, -root.rake, 0, seamClip.lean, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1) }
    Item {
      id: seamInner
      x: seamClip.shift - seamClip.x0
      width: seamClip.parent ? seamClip.parent.width : 0
      height: seamClip.height
      transform: Matrix4x4 { matrix: Qt.matrix4x4(1, root.rake, 0, -seamClip.lean, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1) }
    }
  }

  // A wallpaper at full-screen framing. The filmstrip thumb stands in, soft,
  // until the stage copy exists or while `full` is off. `hurry` holds back a
  // stage copy not asked for yet, and leaves one that was alone.
  component Wallpaper: Item {
    id: wallpaper
    property string key: ""
    property bool full: true
    property bool hurry: false
    property string stageKey: ""
    function aim() { stageKey = full && (!hurry || stageKey === key) ? key : "" }
    onKeyChanged: aim()
    onFullChanged: aim()
    onHurryChanged: aim()
    readonly property bool fullReady: stageImg.status === Image.Ready
    readonly property bool ready: key !== "" && (fullReady || softImg.status === Image.Ready)
    CacheImage {
      id: softImg
      anchors.fill: parent
      path: Model.thumbPath(root.thumbsDir, wallpaper.key)
      sourceSize: Qt.size(640, 360)
      visible: !wallpaper.fullReady
    }
    CacheImage {
      id: stageImg
      anchors.fill: parent
      path: Model.stagePath(root.thumbsDir, wallpaper.stageKey, root.stageW, root.stageH)
      sourceSize: Qt.size(root.stageW, root.stageH)
      cache: false
    }
  }

  // The understudy. Bottom is above the desktop's Background layer and below
  // windows and the bar, and an empty mask lets every click through.
  LazyLoader {
    active: root.underKey !== ""
    PanelWindow {
      screen: panel.screen
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.namespace: "swatch-understudy"
      WlrLayershell.layer: WlrLayer.Bottom
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore
      mask: Region {}
      Wallpaper {
        anchors.fill: parent
        key: root.underKey
        opacity: root.underOpacity
        onFullReadyChanged: if (fullReady) { underDeadline.stop(); root.underReady = true; root.liftIfPending() }
      }
    }
  }

  // ---------------------------------------------------------------- window

  PanelWindow {
    id: panel
    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "swatch"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    readonly property real dpr: screen ? screen.devicePixelRatio : 1

    // Full screen, bar band included. This used to carve out the bar's band so
    // the real bar showed through and retinted live — Swatch sits on
    // WlrLayer.Overlay, above the bar's Top, so a hole was the only way to see
    // it. But the carve-out is only honest when the bar paints that whole band,
    // and nothing Swatch can read says whether it does: shell.bar exposes
    // position, size, transparent and hidden, not what is actually painted. A
    // bar that fills its window only partly — a floating pill in a transparent
    // band, say — turned the rest of the band into a hole onto the wallpaper
    // being left, showing the old theme hard against the candidate's.
    //
    // So the wallpaper now runs to every edge and no bar is previewed. That
    // loses the live retint, which was a real thing to give up; it buys a stage
    // with no geometry that depends on another plugin's internals.
    Item {
      id: stage
      anchors.fill: parent
      clip: true

      // Fade as one picture. Without a layer the ground and the wallpaper over
      // it blend separately, and the ground washes through halfway. Only for
      // the lift: a layer this size costs a render target.
      layer.enabled: liftUp.running

      Rectangle { anchors.fill: parent; color: root.bg }

      // Screen geometry, which the stage now also has. PreserveAspectCrop fits
      // the image to whatever rect it is handed, so this has to be the same
      // rect the desktop's own wallpaper is fitted to or the preview frames
      // every wallpaper slightly differently from the thing it is previewing —
      // and the hand-off at the end of the exit snaps. Kept explicit rather
      // than anchored to the stage so that stays true if the stage is ever
      // inset again.
      Item {
        id: wallpaperLayer
        width: panel.width
        height: panel.height

        // The ramp has to be in ALPHA, not in grey: MultiEffect thresholds the
        // mask's alpha channel and ignores its colour. A black-to-white ramp is
        // opaque end to end, so the whole image flips the moment the threshold
        // crosses it — which looks like nothing happening. White throughout,
        // transparent to opaque. It is never drawn, only sampled.
        Item {
          id: wipeMask
          anchors.fill: parent
          visible: false
          layer.enabled: true

          Rectangle {
            anchors.fill: parent
            gradient: Gradient {
              GradientStop { position: 0.0; color: root.scrubDir > 0 ? "#00ffffff" : "#ffffffff" }
              GradientStop { position: 1.0; color: root.scrubDir > 0 ? "#ffffffff" : "#00ffffff" }
            }
          }
        }

        Repeater {
          id: wallpapers
          model: root.panelCount
          SeamClip {
            id: slab
            required property int index
            readonly property int seam: root.seamOf(index)
            readonly property bool centre: seam === root.seamTarget
            readonly property string key: root.seamKeys[seam] || ""
            x0: root.seamX(seam - root.seamPos)
            x1: root.seamX(seam + 1 - root.seamPos)
            shift: root.seamShift(seam - root.seamPos)
            visible: x1 > x0
            readonly property bool ready: front.ready
            readonly property bool fullReady: front.key === key && front.fullReady

            // Two pictures, so a key that changes in view — a background step, a
            // filter — is loaded behind the one showing and brought in over it.
            // The spare is empty at rest. Neighbours load at stage size and the
            // two pairs beyond them stay on their thumbs: three screen-size images at
            // rest, one or two more while something is changing.
            property bool flipped: false
            readonly property Wallpaper front: flipped ? second : first
            readonly property Wallpaper back: flipped ? first : second
            property bool bringing: false
            property bool swept: false
            property real mix: 0

            onKeyChanged: {
              if (bringing) settle()
              if (front.key === key) { back.key = ""; return }
              if (root.viewReady && !root.applying && visible && front.ready && key) {
                back.key = key
                if (back.ready) bring()
              } else {
                back.key = ""
                front.key = key
              }
            }
            function bring() {
              if (bringing || back.key !== key) return
              swept = centre && root.scrubAxis === "bg" && !root.scrubQuick && !root.rebuilding
              mix = 0
              if (swept) { root.wipeT = 1 + root.wipeSpread; root.wiping = true }
              bringing = true
              mixRun.duration = root.motion(swept ? root.wipeMs : 130)
              mixRun.restart()
            }
            function settle() {
              mixRun.stop()
              if (swept) root.wiping = false
              bringing = false
              swept = false
              flipped = !flipped
              back.key = ""
            }
            // The threshold runs from above the ramp's range to below it, so
            // the reveal starts with nothing and finishes with everything.
            // Constant velocity: an eased wipe reads as a fade.
            onMixChanged: if (swept) root.wipeT = 1 + root.wipeSpread - mix * (1 + 2 * root.wipeSpread)
            NumberAnimation { id: mixRun; target: slab; property: "mix"; from: 0; to: 1; onFinished: slab.settle() }

            Wallpaper {
              id: first
              anchors.fill: parent
              full: Math.abs(slab.seam - root.seamRest) <= 1
              hurry: root.bgHurry
              readonly property bool rising: slab.bringing && slab.back === first
              z: rising ? 1 : 0
              opacity: slab.front === first ? 1 : rising ? (slab.swept ? 1 : slab.mix) : 0
              onReadyChanged: if (ready && slab.back === first) slab.bring()
              layer.enabled: rising && slab.swept
              layer.effect: MultiEffect { maskEnabled: true; maskSource: wipeMask; maskThresholdMin: root.wipeT; maskSpreadAtMin: root.wipeSpread }
            }
            Wallpaper {
              id: second
              anchors.fill: parent
              full: first.full
              hurry: root.bgHurry
              readonly property bool rising: slab.bringing && slab.back === second
              z: rising ? 1 : 0
              opacity: slab.front === second ? 1 : rising ? (slab.swept ? 1 : slab.mix) : 0
              onReadyChanged: if (ready && slab.back === second) slab.bring()
              layer.enabled: rising && slab.swept
              layer.effect: MultiEffect { maskEnabled: true; maskSource: wipeMask; maskThresholdMin: root.wipeT; maskSpreadAtMin: root.wipeSpread }
            }
          }
        }

        // The animated alternative, sitting over the still it belongs to.
        //
        // It fades rather than cuts only because the clip may not open on the
        // frame the still shows: where it does — an ARRIVE clip held on its
        // final frame — the cross-fade is a no-op between identical pictures,
        // which is the intended cheap case. The wipe and the exit blackout
        // already cover the seams at either end of a scrub, so nothing here
        // needs to coordinate with them beyond getting out of the way.
        //
        // One slot per clip (see videoSlots): the live one plus its neighbours
        // and whichever is still fading out. Only the live slot ever plays or is
        // seen; the rest are open and paused, which is the whole point of them.
        // On a machine without qt6-multimedia every one of these Loaders lands
        // in Loader.Error with a null `item` — every guard below is then false
        // and the picker shows stills.
        Repeater {
          id: videoStages
          model: root.videoSlotCount
          SeamClip {
            id: videoClip
            required property int index
            readonly property alias loader: videoSlot
            readonly property int seam: videoSlot.live ? root.seamTarget : root.videoPrevSeam
            x0: root.seamX(seam - root.seamPos)
            x1: root.seamX(seam + 1 - root.seamPos)
            shift: root.seamShift(seam - root.seamPos)
            // The live clip paints over the one handing off to it, whichever
            // slot indices the two happen to occupy.
            z: videoSlot.live ? 3 : 2
            Loader {
              id: videoSlot
              readonly property int index: videoClip.index
              readonly property string key: root.videoSlots[index]
              readonly property bool live: key !== "" && key === root.selectedVideoKey
              readonly property bool motion: status === Loader.Ready && item
                && item.motionPlaying && live
              // The clip handing off. It has to keep the screen, opaque, until the
              // incoming one has it: two clips fading past each other at 0.5 leave
              // (1-0.5)*(1-0.5) = 25% of the still showing through at the midpoint,
              // which was the flash this whole change set out to remove and which a
              // dual fade cannot avoid — alpha never sums back to opaque. The still
              // slots have always known this: during a wipe both sides are opaque
              // and the mask does the work.
              readonly property bool outgoing: key !== "" && !live
                && key === root.videoPrevKey && root.videoHandoff
              anchors.fill: parent
              active: root.opened && key !== ""
              asynchronous: true
              source: "VideoStage.qml"
              opacity: status !== Loader.Ready || !item ? 0
                : live ? (root.applying ? (item.framed ? root.exitClip : 0) : item.showing ? 1 : 0)
                       : (outgoing && item.framed ? 1 : 0)
              visible: opacity > 0
              // Revealed by the same sweep as the still it belongs to, rather than
              // dissolved in after it. This is what the design note always claimed
              // happened — "the wipe masks a clip's start exactly as it masks a
              // still's" — and did not, because this layer was a sibling of the
              // slots with its own fade instead of a participant in theirs.
              layer.enabled: root.wiping && live
              layer.effect: MultiEffect {
                maskEnabled: true
                maskSource: wipeMask
                maskThresholdMin: root.wipeT
                maskSpreadAtMin: root.wipeSpread
              }
              // Short on purpose. This has to land inside the wipe that revealed
              // the background, not resolve lazily after it — otherwise the clip
              // arrives as its own separate event. It is also the seam the design
              // note warns about: on a DEPART clip it is a no-op between identical
              // frames, but on an ARRIVE clip it dissolves two different views of
              // one scene, and a long dissolve there ghosts anything moving.
              //
              // Only off the wipe's path: during a wipe the mask is the transition
              // and both sides are held opaque, so fading here would reintroduce
              // the bleed the mask exists to avoid. The outgoing slot never fades
              // either — it cuts once videoHandoff lapses, by which time the
              // incoming clip is opaque on top of it and the cut cannot be seen.
              Behavior on opacity {
                enabled: !root.wiping && !root.applying && videoSlot.live
                NumberAnimation { duration: root.motion(140); easing.type: Easing.InOutQuad }
              }
              onMotionChanged: root.syncVideoMoving()
              onLoaded: {
                item.source = Qt.binding(function() {
                  return Util.fileUrl(Model.videoPath(root.thumbsDir, videoSlot.key))
                })
                item.active = Qt.binding(function() {
                  return root.videoSlotsLoadable && videoSlot.key !== ""
                })
                item.playing = Qt.binding(function() {
                  return videoSlot.live && root.videoArmed && root.videoAvailable
                })
                // Only the live clip's failure should disarm: a neighbour that
                // cannot open is a preload we simply do not get.
                item.failed.connect(function() { if (videoSlot.live) root.videoArmed = false })
              }
            }
          }
        }
      }

      // Neighbours sit back under the candidate's own ground, clearing as the
      // seams open on them, and over their clips as well as their stills.
      Repeater {
        model: root.panelCount
        SeamClip {
          id: shade
          required property int index
          readonly property real off: root.seamOf(index) - root.seamPos
          x0: root.seamX(off)
          x1: root.seamX(off + 1)
          visible: x1 > x0
          Rectangle { anchors.fill: parent; color: root.seamGround; opacity: 0.55 * Math.min(1, Math.abs(shade.off)) }
        }
      }
      // The seams: a band of the ground with a line of the accent in it. The
      // band is also what hides the unantialiased edge of the clips.
      Repeater {
        model: 4
        Rectangle {
          id: seamLine
          required property int index
          x: root.seamX(root.seamBase - 1 + index - root.seamPos) - width / 2
          width: root.seamBand
          height: stage.height
          color: root.seamGround
          antialiasing: true
          transform: Matrix4x4 { matrix: Qt.matrix4x4(1, -root.rake, 0, root.seamLean, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1) }
          Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: root.sp(2)
            height: parent.height
            color: root.seamAccent
            antialiasing: true
          }
        }
      }

      // The filter matched nothing. Dim the wallpaper rather than leaving the
      // last match sitting there full-strength looking like a result — the
      // stage is showing a theme that is no longer in the list.
      Rectangle {
        anchors.fill: parent
        color: root.bg
        opacity: root.rows.length === 0 && root.themes.length > 0 ? 0.72 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: root.motion(200); easing.type: Easing.OutQuad } }
      }

      // Scrims: a light lid at the top for the title, a heavier one at the
      // bottom for the strip. Both in the candidate's own background colour.
      Rectangle {
        opacity: root.chromeOpacity
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Math.round(parent.height * 0.32)
        gradient: Gradient {
          GradientStop { position: 0.0; color: Util.alpha(root.bg, 0.55) }
          GradientStop { position: 1.0; color: Util.alpha(root.bg, 0.0) }
        }
      }
      Rectangle {
        opacity: root.chromeOpacity
        anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
        height: Math.round(parent.height * 0.42)
        gradient: Gradient {
          GradientStop { position: 0.0; color: Util.alpha(root.bg, 0.0) }
          GradientStop { position: 1.0; color: Util.alpha(root.bg, 0.94) }
        }
      }

      MouseArea { anchors.fill: parent; enabled: !root.applying; onClicked: function(m) { root.stageClicked(m.x, m.y) } }

      FocusScope {
        id: keys
        anchors.fill: parent
        focus: true
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          event.accepted = true
          if (root.applying) return          // committed; the exit is running
          var k = event.key
          if (!root.viewReady) { if (k === Qt.Key_Escape) root.dismiss(); return }
          if (event.modifiers === Qt.ControlModifier && k === Qt.Key_F) root.toggleFavoritesOnly()
          else if (!root.searching && event.modifiers === Qt.NoModifier && k === Qt.Key_F) root.toggleFavorite()
          else if ((event.modifiers & Qt.ControlModifier) && k === Qt.Key_H) root.toggleShowHidden()
          else if ((event.modifiers & Qt.ControlModifier) && k === Qt.Key_Z) root.restoreLastHidden()
          else if (k === Qt.Key_Delete && !root.searching) root.toggleBackgroundHidden()
          else if (k === Qt.Key_Escape) { if (root.searching) root.endSearch(); else root.dismiss() }
          else if (!root.searching && event.modifiers === Qt.NoModifier && (k === Qt.Key_Space || k === Qt.Key_Slash)) root.beginSearch()
          else if (!root.searching && event.modifiers === Qt.NoModifier && k === Qt.Key_H) root.move(-1, true)
          else if (!root.searching && event.modifiers === Qt.NoModifier && k === Qt.Key_L) root.move(1, true)
          else if (!root.searching && event.modifiers === Qt.NoModifier && k === Qt.Key_K) root.moveBackground(-1)
          else if (!root.searching && event.modifiers === Qt.NoModifier && k === Qt.Key_J) root.moveBackground(1)
          else if (k === Qt.Key_Return || k === Qt.Key_Enter) root.apply()
          else if (k === Qt.Key_Left) root.move(-1, true)
          else if (k === Qt.Key_Right) root.move(1, true)
          else if (k === Qt.Key_Up) root.moveBackground(-1)
          else if (k === Qt.Key_Down) root.moveBackground(1)
          else if (k === Qt.Key_PageUp) root.move(-5, false)
          else if (k === Qt.Key_PageDown) root.move(5, false)
          else if (k === Qt.Key_Home) root.jumpTo(0)
          else if (k === Qt.Key_End) root.jumpTo(root.rows.length - 1)
          else if (root.searching && Util.editsFilter(event, root.filterText)) root.setFilter(Util.editedFilter(event, root.filterText))
          else if (root.searching && event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127
                   && (event.modifiers === Qt.NoModifier || event.modifiers === Qt.ShiftModifier))
            root.setFilter(root.filterText + event.text)
          else event.accepted = false
        }
      }

      // ---- title block
      Column {
        id: titleBlock
        opacity: root.chromeOpacity
        anchors { left: parent.left; top: parent.top; leftMargin: Math.round(root.sliver + root.seamLean - root.sp(52) * root.rake) + root.sp(24); topMargin: root.sp(52) }
        spacing: root.sp(12)
        visible: !!root.selected

        Row {
          spacing: root.sp(10)
          Text {
            id: titleName
            text: root.selected ? root.selected.name : ""
            textFormat: Text.PlainText
            color: root.titleInk
            font.family: Style.fontFamily
            font.pixelSize: Math.round(root.sp(44) * Math.sqrt(root.k))
            font.weight: Font.Bold
            font.letterSpacing: -1
            style: Text.Raised
            styleColor: Util.alpha(root.bg, 0.6)
          }
          Item {
            anchors.verticalCenter: parent.verticalCenter
            width: titleStarGlyph.implicitWidth
            height: titleStarGlyph.implicitHeight

            // Scrubbing onto or off a favourite fades the star, as it always
            // has. Starring one is an act, so it gets an arrival: the glyph
            // overshoots in and a ring goes out from it. The ring widens rather
            // than scales so its stroke stays a hairline as it fades.
            Rectangle {
              id: titleStarRing
              property real spread: 0.6
              anchors.centerIn: parent
              width: Math.round(titleStarGlyph.font.pixelSize * spread)
              height: width
              radius: width / 2
              color: "transparent"
              border.color: titleName.color
              border.width: root.sp(2)
              opacity: 0
            }
            Item {
              id: titleStarPop
              anchors.fill: parent
              Text {
                id: titleStarGlyph
                text: "★"
                color: titleName.color
                font.family: Style.fontFamily
                font.pixelSize: root.sp(28)
                opacity: root.selectedFavorite ? 1 : 0
                scale: opacity > 0 ? 1 : 0.65
                Behavior on opacity { NumberAnimation { duration: root.motion(150) } }
                Behavior on scale { enabled: root.viewReady && !root.rebuilding; NumberAnimation { duration: root.motion(200); easing.type: Easing.OutCubic } }
              }
            }
            ParallelAnimation {
              id: titleStarBurst
              NumberAnimation { target: titleStarPop; property: "scale"; from: 0.45; to: 1; duration: root.motion(420); easing.type: Easing.OutBack; easing.overshoot: 3 }
              NumberAnimation { target: titleStarRing; property: "spread"; from: 0.6; to: 2.1; duration: root.motion(520); easing.type: Easing.OutCubic }
              NumberAnimation { target: titleStarRing; property: "opacity"; from: 0.9; to: 0; duration: root.motion(520); easing.type: Easing.OutQuad }
            }
            Connections {
              target: root
              // Runs inside the preferences write, while favoritePulse is set.
              function onSelectedFavoriteChanged() {
                if (!root.favoritePulse || !root.selected || root.selected.name !== root.favoritePulse) return
                titleStarBurst.stop()
                titleStarPop.scale = 1
                titleStarRing.opacity = 0
                if (root.selectedFavorite) titleStarBurst.start()
              }
            }
          }
        }
        Row {
          Repeater {
            model: 6
            Rectangle { required property int index; width: root.paletteSwatchW; height: Math.round(root.sp(10) * Math.sqrt(root.k)); color: root.blend(Model.ansi(root.themeFrom)[index], Model.ansi(root.themeTo)[index]) }
          }
        }
        // Backgrounds: a vertical filmstrip under its own playhead. The theme
        // strip's gate would crowd a card this size, so here the line stays and
        // the border does the marking. Only when there is something to choose.
        Item {
          id: bgArea
          visible: !!root.selected && (root.selected.backgrounds.length > 1 || root.selectedHiddenCount > 0)
          width: root.bgThumbW + root.sp(120)
          height: root.bgStripH
          readonly property real selectedCenter: root.bgThumbH / 2
          // The theme card's own lean, taken off this card's height so the two
          // strips' edges come out parallel. A stack does not need the shape
          // turned to suit its axis — under one shear the tops and bottoms stay
          // level and only the sides move, whichever way the strip runs.
          readonly property int skew: Math.round(root.bgThumbH * root.rake)

          ListView {
            id: bgStrip
            width: root.bgThumbW
            height: root.bgStripH
            orientation: ListView.Vertical
            model: root.selected ? root.selected.backgrounds : []
            // A quiet end marker, part of the scrollable content. It is not
            // a selectable wallpaper or a control; Ctrl+H reveals hidden items.
            footer: Item {
              width: bgStrip.width
              height: root.hiddenFooterHeight
              visible: height > 0
              Accessible.role: Accessible.StaticText
              Accessible.name: root.selectedHiddenCount + " hidden backgrounds"
              Row {
                anchors.centerIn: parent
                spacing: root.sp(6)
                opacity: 0.4
                HiddenEye { width: root.sp(14); height: root.sp(14); anchors.verticalCenter: parent.verticalCenter }
                Text {
                  text: root.selectedHiddenCount + " hidden · Ctrl+H to show"
                  color: root.fg
                  font.family: Style.fontFamily
                  font.pixelSize: root.fz.caption
                }
              }
            }
            spacing: root.sp(8)
            clip: true
            currentIndex: root.bgIndex
            // A fixed top slot: the strip moves through it, while the label
            // and marker stay still. Strict range also holds the last item at
            // the top instead of pushing it down to fill the viewport.
            highlightRangeMode: ListView.StrictlyEnforceRange
            preferredHighlightBegin: 0
            preferredHighlightEnd: root.bgThumbH
            highlightMoveDuration: root.motion(root.viewReady && !root.rebuilding ? 140 : 0)
            cacheBuffer: root.bgThumbH * 8
            reuseItems: true
            boundsBehavior: Flickable.StopAtBounds
            onCurrentIndexChanged: {
              if (!root.rebuilding && root.viewReady && currentIndex >= 0 && currentIndex !== root.bgIndex) root.bgIndex = currentIndex
            }

            delegate: Item {
              id: bgCell
              required property int index
              required property var modelData
              readonly property bool sel: index === root.bgIndex
              readonly property bool hidden: !!root.selected && Model.isHidden(root.preferences, root.selected.name, modelData)
              z: sel ? 1 : 0
              readonly property string key: root.selected && root.selected.bgKeys ? (root.selected.bgKeys[index] || "") : ""
              width: root.bgThumbW
              height: root.bgThumbH

              Item {
                anchors.fill: parent
                opacity: bgCell.sel ? 1 : bgCell.hidden ? 0.3 : 0.72
                // The selected card fills the reserved frame; neighbors sit
                // back so enlargement cannot clip at the first or last row.
                transformOrigin: Item.Center
                scale: bgCell.sel ? 1.0 : 0.88
                Behavior on opacity { NumberAnimation { duration: root.motion(120) } }
                Behavior on scale { enabled: root.viewReady && !root.rebuilding; NumberAnimation { duration: root.motion(120) } }

                Item {
                  anchors.fill: parent
                  layer.enabled: true
                  layer.smooth: true
                  layer.effect: MultiEffect {
                    maskEnabled: true
                    maskSource: bgCardMask
                    maskThresholdMin: 0.3
                    maskSpreadAtMin: 0.3
                  }
                  Rectangle {
                    anchors.fill: parent
                    color: Util.alpha(root.cardGround, 0.6)
                  }
                  CacheImage {
                    anchors.fill: parent
                    path: Model.thumbPath(root.thumbsDir, bgCell.key)
                    cache: true
                    sourceSize: Qt.size(Math.round(width * panel.dpr), Math.round(height * panel.dpr))
                    visible: status === Image.Ready
                  }
                }
                // The border is the marking here — a card this size has no gate
                // around it — so it is stroked outside the mask, where the soft
                // edge cannot eat half the accent.
                Shape {
                  anchors.fill: parent
                  antialiasing: true
                  preferredRendererType: Shape.CurveRenderer
                  ShapePath {
                    fillColor: "transparent"
                    strokeWidth: bgCell.sel ? root.sp(2) : 1
                    strokeColor: bgCell.sel ? root.accent : Util.alpha(root.fg, 0.22)
                    startX: bgArea.skew; startY: 0
                    PathLine { x: bgCell.width; y: 0 }
                    PathLine { x: bgCell.width - bgArea.skew; y: bgCell.height }
                    PathLine { x: 0; y: bgCell.height }
                    PathLine { x: bgArea.skew; y: 0 }
                  }
                }
              }
              Rectangle {
                anchors { right: parent.right; bottom: parent.bottom; margins: root.sp(8) }
                visible: bgCell.hidden
                width: root.sp(28)
                height: root.sp(28)
                radius: root.sp(4)
                color: Util.alpha(root.cardGround, 0.92)
                HiddenEye { anchors.centerIn: parent }

              }
              MouseArea {
                anchors.fill: parent
                onClicked: root.bgIndex = bgCell.index
                onDoubleClicked: { root.bgIndex = bgCell.index; root.apply() }
              }
            }
          }

          // No painted edge fades: the wallpaper is visible through empty
          // space, so a theme-colored overlay would leave rectangular patches.
          // The playhead leans with the cards it marks. Under one shear a
          // vertical line is not vertical any more, and a straight one beside a
          // leaning card is the thing that would read as pointing elsewhere.
          Shape {
            id: playhead
            x: -root.sp(10)
            y: Math.round(bgArea.selectedCenter - height / 2)
            width: Math.round(height * root.rake)
            height: root.bgThumbH + root.sp(8)
            antialiasing: true
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
              fillColor: "transparent"
              strokeColor: root.fg
              strokeWidth: root.sp(2)
              capStyle: ShapePath.FlatCap
              startX: playhead.width; startY: 0
              PathLine { x: 0; y: playhead.height }
            }
          }

          Column {
            anchors { left: bgStrip.right; leftMargin: root.sp(14) }
            y: Math.round(bgArea.selectedCenter - height / 2)
            spacing: root.sp(4)
            Text { text: root.selected ? (root.bgIndex + 1) + " / " + root.selected.backgrounds.length : ""; color: root.fg; font.family: Style.fontFamily; font.pixelSize: root.fz.title; font.weight: Font.DemiBold }
            Text { text: "backgrounds"; color: root.fg; opacity: 0.7; font.family: Style.fontFamily; font.pixelSize: root.fz.caption }
            Text { text: "↑ ↓"; color: root.fg; opacity: 0.5; font.family: Style.fontFamily; font.pixelSize: root.fz.caption }
          }

          MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.NoButton
            onWheel: function(w) { root.wheeled(w, false) }
          }
        }
      }

      // ---- samples: the palette doing its actual job
      // Two complementary clips reveal actual palette changes, including the
      // translucent grounds. Neither palette is painted under the other.
      Item {
        id: previews
        property var currentTheme: null
        property var previousTheme: null
        property real progress: 1
        property int direction: 1
        property int durationMs: 240
        property real travel: 0
        // Cut on the same slant as the stage, so it has to start and end past
        // the lean at either side.
        readonly property real lean: height * root.rake / 2
        readonly property real seam: -lean + (width + 2 * lean) * (direction > 0 ? 1 - progress : progress)
        readonly property real drift: direction * travel * Math.pow(1 - progress, 3)
        width: incomingSamples.width + root.sp(32)
        height: incomingSamples.implicitHeight + root.sp(4)
        anchors { right: parent.right; top: parent.top; rightMargin: Math.round(root.sliver - root.seamLean + root.sp(52) * root.rake) + root.sp(12); topMargin: root.sp(52) }
        property real readingOpacity: root.previewsQuiet && !previewHover.hovered ? 0.32 : 1
        Behavior on readingOpacity {
          NumberAnimation { duration: root.motion(root.previewsQuiet && !previewHover.hovered ? 500 : 120); easing.type: Easing.OutQuad }
        }
        opacity: root.chromeOpacity * readingOpacity
        HoverHandler { id: previewHover }
        visible: !!root.selected

        function reset() {
          paletteSweep.stop()
          currentTheme = root.selected
          previousTheme = null
          progress = 1
        }

        function updateTheme() {
          var next = root.selected
          if (next === currentTheme) return
          var animate = root.opened && !root.applying && !root.landing
            && currentTheme && next && currentTheme.name !== next.name
          paletteSweep.stop()
          previousTheme = currentTheme
          currentTheme = next
          if (!animate) { progress = 1; previousTheme = null; return }
          direction = root.scrubDir
          durationMs = root.scrubRapid || root.scrubQuick ? 140 : 240
          travel = root.sp(root.scrubRapid || root.scrubQuick ? 4 : 12)
          progress = 0
          paletteSweep.restart()
        }

        Connections {
          target: root
          // Let selection-derived bindings settle before taking the palette.
          function onSelectedChanged() { Qt.callLater(previews.updateTheme) }
          function onOpenedChanged() { previews.reset() }
          function onApplyingChanged() { if (root.applying) previews.reset() }
        }

        NumberAnimation {
          id: paletteSweep
          target: previews
          property: "progress"
          from: 0; to: 1
          duration: root.motion(previews.durationMs)
          easing.type: Easing.Linear
          onFinished: previews.previousTheme = null
        }

        SeamClip {
          x0: previews.direction > 0 ? previews.seam : -previews.lean
          x1: previews.direction > 0 ? previews.width + previews.lean : previews.seam
          SamplePanels {
            id: incomingSamples
            x: root.sp(16)
            y: 1
            theme: previews.currentTheme
            drift: previews.drift
          }
        }
        SeamClip {
          x0: previews.direction > 0 ? -previews.lean : previews.seam
          x1: previews.direction > 0 ? previews.seam : previews.width + previews.lean
          visible: previews.progress < 1
          SamplePanels {
            x: root.sp(16)
            y: 1
            theme: previews.previousTheme
            drift: previews.drift
          }
        }
      }

      component SamplePanels: Column {
        id: samples
        property var theme: null
        property real drift: 0
        readonly property var ansi: Model.ansi(theme)
        readonly property color bg: theme ? theme.colors.background || "#101315" : "#101315"
        readonly property color fg: theme ? theme.colors.foreground || "#cacccc" : "#cacccc"
        readonly property color accent: theme ? theme.colors.accent || fg : fg
        // Two panels, one shear. Each leans by the rake taken off its own
        // height — so their edges are parallel to each other and to the cards —
        // and each is pushed right by however much shear has accumulated below
        // it, so the two left edges make one continuous line down the stack
        // instead of sawtoothing back out at the gap. The sizes come off the
        // panels' content and not their laid-out heights: a height that
        // included its own skew would define the skew in terms of itself.
        readonly property int gap: root.sp(10)
        readonly property int padding: root.sp(10)
        // Width between the slanted edges. Add each panel's own skew to its
        // bounding box so the taller code sample doesn't look narrower.
        readonly property int panelW: Math.ceil(Math.max(sample.implicitWidth, code.implicitWidth)) + padding * 2
        readonly property int hTerm: sample.implicitHeight + padding * 2
        readonly property int hCode: code.implicitHeight + padding * 2
        readonly property int skewTerm: Math.round(hTerm * root.rake)
        readonly property int skewCode: Math.round(hCode * root.rake)
        readonly property int xTerm: Math.round((gap + hCode) * root.rake)
        width: panelW + skewTerm + xTerm
        spacing: gap
        visible: !!samples.theme

      Item {
        id: termPanel
        transform: Translate { x: samples.drift }
        x: samples.xTerm
        width: samples.panelW + samples.skewTerm
        height: samples.hTerm
        visible: !!samples.theme

        // Filled and stroked as one path. No mask: the panel's ground is a flat
        // colour a Shape can lay down itself, and the text is inset clear of
        // both cut corners, so a layer per panel would buy nothing.
        Shape {
          anchors.fill: parent
          antialiasing: true
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            fillColor: Util.alpha(samples.bg, 0.88)
            strokeColor: samples.accent
            strokeWidth: 1
            startX: samples.skewTerm; startY: 0
            PathLine { x: termPanel.width; y: 0 }
            PathLine { x: termPanel.width - samples.skewTerm; y: termPanel.height }
            PathLine { x: 0; y: termPanel.height }
            PathLine { x: samples.skewTerm; y: 0 }
          }
        }

        Column {
          id: sample
          anchors { left: parent.left; top: parent.top; leftMargin: samples.padding + samples.skewTerm; topMargin: samples.padding }
          spacing: 0
          readonly property int px: root.samplePx
          readonly property string ff: Style.fontFamily
          Text { textFormat: Text.RichText; font.family: sample.ff; font.pixelSize: sample.px; color: samples.fg
            text: '<span style="color:' + samples.accent + '">❯</span> <span style="color:' + samples.ansi[4] + '">~/dev/omarchy</span> <span style="color:' + samples.ansi[2] + '"> main</span>' }
          Text { textFormat: Text.RichText; font.family: sample.ff; font.pixelSize: sample.px; color: samples.fg
            text: '<span style="color:' + samples.accent + '">❯</span> ls' }
          Text { textFormat: Text.RichText; font.family: sample.ff; font.pixelSize: sample.px; color: samples.fg
            text: '<b><span style="color:' + samples.ansi[4] + '">bin/</span>&nbsp;&nbsp;<span style="color:' + samples.ansi[4] + '">shell/</span>&nbsp;&nbsp;<span style="color:' + samples.ansi[4] + '">themes/</span></b>&nbsp;&nbsp;README.md&nbsp;&nbsp;<span style="color:' + samples.ansi[2] + '">install.sh</span>' }
          Text { textFormat: Text.RichText; font.family: sample.ff; font.pixelSize: sample.px; color: samples.fg
            text: '<span style="color:' + samples.accent + '">❯</span> git status --short' }
          Text { textFormat: Text.RichText; font.family: sample.ff; font.pixelSize: sample.px; color: samples.fg
            text: '<span style="color:' + samples.ansi[1] + '">&nbsp;M</span> shell/plugins/swatch/Swatch.qml' }
          Text { textFormat: Text.RichText; font.family: sample.ff; font.pixelSize: sample.px; color: samples.fg
            text: '<span style="color:' + samples.ansi[0] + '">??</span> index.sh <span style="color:' + samples.ansi[3] + '">→</span> <span style="color:' + samples.ansi[5] + '">thumbs.sh</span>' }
          Row { spacing: root.sp(6)
            Text { id: prompt; text: "❯"; color: samples.accent; font.family: sample.ff; font.pixelSize: sample.px }
            Rectangle { width: prompt.implicitWidth; height: prompt.implicitHeight; color: samples.accent; anchors.verticalCenter: parent.verticalCenter } }
        }
      }

      // A small Rails model, in homage to where Omarchy comes from.
      Item {
        id: codePanel
        transform: Translate { x: samples.drift * 0.55 }
        x: 0
        width: samples.panelW + samples.skewCode
        height: samples.hCode

        Shape {
          anchors.fill: parent
          antialiasing: true
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            fillColor: Util.alpha(samples.bg, 0.88)
            strokeColor: Util.alpha(samples.fg, 0.35)
            strokeWidth: 1
            startX: samples.skewCode; startY: 0
            PathLine { x: codePanel.width; y: 0 }
            PathLine { x: codePanel.width - samples.skewCode; y: codePanel.height }
            PathLine { x: 0; y: codePanel.height }
            PathLine { x: samples.skewCode; y: 0 }
          }
        }

        Column {
          id: code
          anchors { left: parent.left; top: parent.top; leftMargin: samples.padding + samples.skewCode; topMargin: samples.padding }
          spacing: 0
          readonly property int px: root.samplePx
          readonly property string ff: Style.fontFamily
          readonly property string kw: samples.accent
          readonly property string kon: samples.ansi[1]
          readonly property string sym: samples.ansi[3]
          readonly property string str: samples.ansi[2]
          readonly property string meth: samples.ansi[4]
          readonly property string cm: Util.alpha(samples.fg, 0.5)
          readonly property string ind: "&nbsp;&nbsp;"

          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: '<span style="color:' + code.cm + '"># app/models/theme.rb</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: '<span style="color:' + code.kw + '">class</span> <span style="color:' + code.kon + '">Theme</span> &lt; <span style="color:' + code.kon + '">ApplicationRecord</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + '<span style="color:' + code.meth + '">belongs_to</span> <span style="color:' + code.sym + '">:author</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + '<span style="color:' + code.meth + '">has_many</span> <span style="color:' + code.sym + '">:backgrounds</span>, <span style="color:' + code.sym + '">dependent:</span> <span style="color:' + code.sym + '">:destroy</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + '<span style="color:' + code.meth + '">validates</span> <span style="color:' + code.sym + '">:name</span>, <span style="color:' + code.sym + '">presence:</span> <span style="color:' + code.kw + '">true</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + '<span style="color:' + code.meth + '">scope</span> <span style="color:' + code.sym + '">:dark</span>, -&gt; { <span style="color:' + code.meth + '">where</span>(<span style="color:' + code.sym + '">mode:</span> <span style="color:' + code.str + '">"dark"</span>) }' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg; text: "&nbsp;" }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + '<span style="color:' + code.kw + '">def</span> <span style="color:' + code.meth + '">apply!</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + code.ind + '<span style="color:' + code.kon + '">Shell</span>.<span style="color:' + code.meth + '">retint</span>(colors)' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + code.ind + 'backgrounds.<span style="color:' + code.meth + '">first</span>&amp;.<span style="color:' + code.meth + '">set!</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: code.ind + '<span style="color:' + code.kw + '">end</span>' }
          Text { textFormat: Text.RichText; font.family: code.ff; font.pixelSize: code.px; color: samples.fg
            text: '<span style="color:' + code.kw + '">end</span>' }
        }
      }
      }

      component HiddenEye: Item {
        id: hiddenEye
        property color ink: root.fg
        width: root.sp(18)
        height: root.sp(18)
        Shape {
          width: 24
          height: 24
          transform: Scale { xScale: hiddenEye.width / 24; yScale: hiddenEye.height / 24 }
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            strokeColor: hiddenEye.ink
            strokeWidth: 1.8
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg { path: "M 2 12 C 6 3 18 3 22 12 C 18 21 6 21 2 12 Z M 15 12 A 3 3 0 1 1 9 12 A 3 3 0 1 1 15 12 M 3 3 L 21 21" }
          }
        }
      }

      // Scope lives inside the search field; theme stars only mark favorites.
      Rectangle {
        id: searchField
        width: root.sp(340)
        height: root.sp(36)
        opacity: root.chromeOpacity
        anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: root.sp(52) }
        radius: root.sp(3)
        color: Util.alpha(root.bg, root.searching ? 0.86 : 0.55)
        border.width: 1
        border.color: root.searching ? Util.alpha(root.accent, 0.8) : Util.alpha(root.fg, 0.16)
        Text {
          anchors { left: parent.left; right: searchHint.left; verticalCenter: parent.verticalCenter; leftMargin: root.sp(12); rightMargin: root.sp(12) }
          text: root.searching ? root.filterText + "▍" : "Search themes"
          textFormat: Text.PlainText
          elide: Text.ElideLeft
          color: root.fg
          opacity: root.searching ? 1 : 0.55
          font.family: Style.fontFamily
          font.pixelSize: root.fz.body
        }
        Text {
          id: searchHint
          anchors { right: parent.right; verticalCenter: parent.verticalCenter; rightMargin: root.sp(12) }
          text: root.searching ? (root.filterText ? "All themes · Esc" : "Esc") : root.favoritesOnly ? "Favorites · Ctrl+F" : "/"
          color: root.fg
          opacity: 0.45
          font.family: Style.fontFamily
          font.pixelSize: root.fz.caption
        }
        MouseArea { anchors.fill: parent; onClicked: root.beginSearch() }
      }

      // Errors and constraints surface briefly; ordinary curation is visual.
      Text {
        anchors { horizontalCenter: parent.horizontalCenter; bottom: stripArea.top; bottomMargin: root.sp(12) }
        text: root.curationMessage
        visible: text.length > 0
        opacity: root.chromeOpacity
        color: root.fg
        font.family: Style.fontFamily
        font.pixelSize: root.fz.caption
        style: Text.Outline
        styleColor: root.bg
      }

      // ---- empty state: the filter ate everything
      Column {
        opacity: root.chromeOpacity
        anchors.centerIn: parent
        spacing: root.sp(10)
        visible: root.rows.length === 0 && root.themes.length > 0

        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          text: root.filterText ? "No themes match “" + root.filterText + "”" : root.favoritesOnly ? "No favorite themes yet" : "No themes available"
          textFormat: Text.PlainText
          color: root.fg
          font.family: Style.fontFamily
          font.pixelSize: Math.round(root.fz.heading * root.k)
          font.weight: Font.DemiBold
          style: Text.Outline
          styleColor: Util.alpha(root.bg, 0.7)
        }
        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          text: root.filterText ? "Esc clears search and returns to navigation" : root.favoritesOnly ? "Turn off Favorites to browse and star a theme" : "Install a theme to get started"
          color: root.fg
          opacity: 0.75
          font.family: Style.fontFamily
          font.pixelSize: root.metaPx
          style: Text.Outline
          styleColor: Util.alpha(root.bg, 0.7)
        }
      }

      // One mask per strip, shared by every card in it: the shape is identical
      // card to card and MultiEffect stretches its source over whatever it
      // masks, so a strip pays for a single mask texture however many cards are
      // in view. They sit outside the strips because both fade on
      // chromeOpacity, and a mask that stops being rendered takes with it every
      // card that reads from it.
      Item {
        id: cardMask
        width: root.thumbW
        height: root.thumbH
        visible: false
        layer.enabled: true
        Shape {
          anchors.fill: parent
          antialiasing: true
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            fillColor: "white"
            strokeColor: "transparent"
            startX: stripArea.skew; startY: 0
            PathLine { x: cardMask.width; y: 0 }
            PathLine { x: cardMask.width - stripArea.skew; y: cardMask.height }
            PathLine { x: 0; y: cardMask.height }
            PathLine { x: stripArea.skew; y: 0 }
          }
        }
      }
      Item {
        id: bgCardMask
        width: root.bgThumbW
        height: root.bgThumbH
        visible: false
        layer.enabled: true
        Shape {
          anchors.fill: parent
          antialiasing: true
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            fillColor: "white"
            strokeColor: "transparent"
            startX: bgArea.skew; startY: 0
            PathLine { x: bgCardMask.width; y: 0 }
            PathLine { x: bgCardMask.width - bgArea.skew; y: bgCardMask.height }
            PathLine { x: 0; y: bgCardMask.height }
            PathLine { x: bgArea.skew; y: 0 }
          }
        }
      }

      // ---- filmstrip running through a fixed gate
      Item {
        id: stripArea
        opacity: root.chromeOpacity
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom; bottomMargin: root.sp(44) }
        // Size for the enlarged card, plus room on both sides for its shadow
        // and gate. Every card shares the same vertical centerline.
        height: Math.ceil(thumbH * liveScale) + root.sp(52)

        readonly property int thumbW: root.thumbW
        readonly property int thumbH: root.thumbH
        readonly property real liveScale: 1.24
        readonly property real idleScale: 0.92
        // Match the cell to the resting artwork so spacing is the visible gap.
        readonly property int cellW: Math.round(thumbW * idleScale)
        // The cards are parallelograms, the way the stock image picker's slices
        // are: the top edge leads the bottom, so the gaps between cards become
        // parallel slanted bands and the strip reads as film running past
        // rather than a row of tiles.
        readonly property int skew: Math.round(root.thumbH * root.rake)

        ListView {
          id: strip
          anchors.fill: parent
          opacity: root.collectionOpacity
          transform: Translate { y: root.collectionOffset }
          orientation: ListView.Horizontal
          // A count, not the rows. Handing a ListView a new array whose
          // contents differ resets it: every card is destroyed and rebuilt, the
          // view goes back to its first card, and currentIndex to 0 — without
          // re-reading its binding, whose input has not moved. Most rebuilds
          // keep the same themes (hiding a background, refreshing the index),
          // and an unchanged count is no change at all, so the cards stay put
          // and just re-read their row.
          model: root.rows.length
          spacing: root.sp(4)
          clip: true
          currentIndex: root.selectedIndex
          highlightRangeMode: ListView.StrictlyEnforceRange
          preferredHighlightBegin: width / 2 - stripArea.cellW / 2
          preferredHighlightEnd: width / 2 + stripArea.cellW / 2
          highlightMoveDuration: root.motion(root.viewReady && !root.rebuilding ? 160 : 0)
          highlightFollowsCurrentItem: true
          cacheBuffer: stripArea.thumbW * 12
          reuseItems: true
          boundsBehavior: Flickable.StopAtBounds
          onCurrentIndexChanged: if (!root.rebuilding && root.viewReady && currentIndex !== root.selectedIndex && currentIndex >= 0) root.selectTheme(currentIndex)

          delegate: Item {
            id: cell
            required property int index
            // Blank for the moment a shorter `rows` has landed and the count
            // that removes this card has not.
            readonly property var theme: root.rows[index] || root.blankRow
            readonly property bool selected: index === root.selectedIndex
            readonly property int pad: Math.ceil((stripArea.thumbW * stripArea.liveScale - stripArea.cellW) / 2) + root.sp(24)
            // 0 → 1 as the star arrives. Overshoots on the way in, which the
            // glyph's scale shows and the name's slide clamps away — a label
            // that bounces reads as jitter, a star that bounces reads as a pop.
            readonly property bool favorite: root.isFavorite(theme.name)
            property real starT: favorite ? 1 : 0
            Behavior on starT {
              enabled: root.favoritePulse === cell.theme.name
              NumberAnimation {
                duration: root.motion(root.favoritePulseOn ? 420 : 200)
                easing.type: root.favoritePulseOn ? Easing.OutBack : Easing.OutCubic
                easing.overshoot: 3
              }
            }
            width: stripArea.cellW
            height: strip.height
            z: selected ? 2 : 0          // the lifted card, and its shadow, over its neighbours

            // A padded box the layer can put the shadow in — the delegate is
            // exactly a card wide, and a layer only renders what it covers. It
            // is live on the selected cell alone, so the strip carries one
            // shadow render target however many themes are in it.
            Item {
              id: lifted
              x: -cell.pad
              width: cell.width + cell.pad * 2
              height: cell.height
              layer.enabled: cell.selected
              layer.effect: MultiEffect {
                shadowEnabled: true
                shadowBlur: 1.0
                blurMax: 20
                shadowVerticalOffset: root.sp(6)
                shadowColor: "#000000"
                shadowOpacity: 0.55
              }

              Item {
                id: card
                x: cell.pad + (cell.width - width) / 2
                y: (lifted.height - height) / 2
                width: stripArea.thumbW
                height: stripArea.thumbH
                transformOrigin: Item.Center
                scale: cell.selected ? stripArea.liveScale : stripArea.idleScale
                Behavior on scale { enabled: root.viewReady && !root.rebuilding; NumberAnimation { duration: root.motion(140); easing.type: Easing.OutQuad } }

                // Everything the card is made of goes through the mask, so the
                // artwork stays upright inside a slanted frame — shearing the
                // card would lean the wallpaper, the palette bar and the name
                // along with it. The outline is stroked outside this layer,
                // where the mask's soft edge cannot eat half of it.
                Item {
                  id: cardFill
                  anchors.fill: parent
                  layer.enabled: true
                  layer.smooth: true
                  layer.effect: MultiEffect {
                    maskEnabled: true
                    maskSource: cardMask
                    maskThresholdMin: 0.3
                    maskSpreadAtMin: 0.3
                  }

                  Rectangle {
                    anchors.fill: parent
                    color: cell.theme.colors.background || "#000"
                  }

                  // Painted card: instant, zero I/O. The thumb lands on top.
                  // Held clear of the cut corner, or the bars come out chopped.
                  Column {
                    anchors { left: parent.left; top: parent.top; topMargin: root.sp(10); leftMargin: root.sp(10) + stripArea.skew }
                    spacing: root.sp(5)
                    Rectangle { width: cell.width * 0.55; height: root.sp(5); color: cell.theme.colors.accent || "#888" }
                    Rectangle { width: cell.width * 0.8; height: root.sp(5); color: cell.theme.colors.foreground || "#ccc"; opacity: 0.8 }
                    Rectangle { width: cell.width * 0.4; height: root.sp(5); color: cell.theme.colors.green || "#8c8" }
                  }
                  CacheImage {
                    anchors.fill: parent
                    path: Model.thumbPath(root.thumbsDir, cell.theme.previewKey)
                    cache: true
                    sourceSize: Qt.size(Math.round(width * panel.dpr), Math.round(height * panel.dpr))
                    visible: status === Image.Ready
                  }
                  // Neighbours sit under a veil of the candidate's own background,
                  // so the falling-back is palette-driven like everything else
                  // here. The palette bar and the name stay above it, legible.
                  Rectangle {
                    anchors.fill: parent
                    color: root.cardGround
                    opacity: cell.selected ? 0 : 0.18
                    Behavior on opacity { NumberAnimation { duration: root.motion(140) } }
                  }
                  Row {
                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                    height: root.sp(4)
                    Repeater {
                      model: Model.ansi(cell.theme)
                      Rectangle {
                        required property var modelData
                        width: card.width / 6
                        height: root.sp(4)
                        color: modelData
                      }
                    }
                  }
                  // The star was once a prefix on the name. It is its own glyph
                  // so it can pop in place while the name moves over for it; the
                  // gap is the space the prefix used to carry.
                  Text {
                    id: cardStar
                    anchors { left: parent.left; baseline: cardName.baseline; leftMargin: root.sp(8) }
                    visible: cell.starT > 0
                    opacity: Math.min(1, cell.starT)
                    scale: 0.2 + 0.8 * cell.starT
                    text: "★"
                    color: cell.theme.colors.foreground || "#fff"
                    font.family: Style.fontFamily
                    font.pixelSize: root.fz.caption
                    style: Text.Outline
                    styleColor: Util.alpha(cell.theme.colors.background || "#000", 0.9)
                  }
                  Text {
                    id: cardName
                    anchors {
                      left: parent.left; bottom: parent.bottom; bottomMargin: root.sp(9)
                      leftMargin: root.sp(8) + Math.round((cardStar.implicitWidth + captionSpace.advanceWidth) * Math.min(1, cell.starT))
                    }
                    text: cell.theme.name
                    textFormat: Text.PlainText
                    color: cell.theme.colors.foreground || "#fff"
                    font.family: Style.fontFamily
                    font.pixelSize: root.fz.caption
                    style: Text.Outline
                    styleColor: Util.alpha(cell.theme.colors.background || "#000", 0.9)
                  }
                }

                // A hairline, never an accent border: the gate does the marking,
                // so the live card can keep its artwork unframed.
                Shape {
                  anchors.fill: parent
                  antialiasing: true
                  preferredRendererType: Shape.CurveRenderer
                  ShapePath {
                    fillColor: "transparent"
                    strokeWidth: 1
                    strokeColor: Util.alpha(cell.theme.colors.foreground || "#fff", cell.selected ? 0.3 : 0.18)
                    startX: stripArea.skew; startY: 0
                    PathLine { x: card.width; y: 0 }
                    PathLine { x: card.width - stripArea.skew; y: card.height }
                    PathLine { x: 0; y: card.height }
                    PathLine { x: stripArea.skew; y: 0 }
                  }
                }
              }
            }
            MouseArea {
              width: cell.selected ? card.width * card.scale : cell.width
              height: parent.height
              anchors.centerIn: parent
              onClicked: root.selectTheme(cell.index)
              onDoubleClicked: { root.selectedIndex = cell.index; root.apply() }
            }
          }
        }

        // The gate. The marker is fixed hardware and the film runs through it,
        // which is the one arrangement that can't be misread as a divider
        // between two cards. Corner brackets only, so nothing boxes in the
        // candidate's artwork, in its own accent over a keyline of its own
        // background — the colour guaranteed to separate that accent from the
        // wallpaper behind it, including the themes whose accent is their
        // foreground. Position and depth carry the marking; the accent is the
        // part that is allowed to be weak.
        Item {
          id: gate
          visible: root.rows.length > 0
          width: Math.round(stripArea.thumbW * stripArea.liveScale) + root.sp(20)
          height: Math.round(stripArea.thumbH * stripArea.liveScale) + root.sp(20)
          x: Math.round((stripArea.width - width) / 2)
          y: Math.round((stripArea.height - height) / 2)

          readonly property int t: root.sp(2)
          readonly property int armW: root.sp(26)
          readonly property int armH: root.sp(18)
          readonly property color keyline: Util.alpha(root.bg, 0.75)
          // The brackets lean with the cards: the shear off the gate's own
          // height, so the gate looks cut from the same film.
          readonly property real skew: gate.height * root.rake

          Repeater {
            model: 4
            Shape {
              id: corner
              required property int index
              readonly property bool onRight: index === 1 || index === 3
              readonly property bool onBottom: index > 1
              // The corner itself, then one step along each of the two edges
              // that meet there — along the top or bottom, and down or up the
              // slant.
              readonly property real vx: onRight ? (onBottom ? gate.width - gate.skew : gate.width) : (onBottom ? 0 : gate.skew)
              readonly property real vy: onBottom ? gate.height : 0
              readonly property real hx: vx + (onRight ? -gate.armW : gate.armW)
              readonly property real sx: vx + (onBottom ? 1 : -1) * gate.skew * gate.armH / gate.height
              readonly property real sy: onBottom ? gate.height - gate.armH : gate.armH

              anchors.fill: parent
              antialiasing: true
              preferredRendererType: Shape.CurveRenderer

              ShapePath {
                fillColor: "transparent"
                strokeColor: gate.keyline
                strokeWidth: gate.t + 2
                capStyle: ShapePath.FlatCap
                joinStyle: ShapePath.MiterJoin
                startX: corner.hx; startY: corner.vy
                PathLine { x: corner.vx; y: corner.vy }
                PathLine { x: corner.sx; y: corner.sy }
              }
              ShapePath {
                fillColor: "transparent"
                strokeColor: root.accent
                strokeWidth: gate.t
                capStyle: ShapePath.FlatCap
                joinStyle: ShapePath.MiterJoin
                startX: corner.hx; startY: corner.vy
                PathLine { x: corner.vx; y: corner.vy }
                PathLine { x: corner.sx; y: corner.sy }
              }
            }
          }
        }

        MouseArea {
          anchors.fill: parent
          acceptedButtons: Qt.NoButton
          onWheel: function(w) { root.wheeled(w, true) }
        }
      }

      // ---- footer
      Text {
        anchors { left: parent.left; bottom: parent.bottom; leftMargin: root.sp(56); bottomMargin: root.sp(14) }
        text: root.rows.length ? (root.selectedIndex + 1) + " / " + root.rows.length + (root.rows.length !== root.themes.length ? "  (" + root.themes.length + " total)" : "") : "no themes match"
        color: root.fg; opacity: 0.75 * root.chromeOpacity
        font.family: Style.fontFamily; font.pixelSize: root.fz.caption
      }
      Row {
        opacity: root.chromeOpacity
        anchors { right: parent.right; bottom: parent.bottom; rightMargin: root.sp(56); bottomMargin: root.sp(14) }
        spacing: root.sp(18)
        Repeater {
          model: ["h/l theme", "j/k background", "/ search", "Ctrl+F favorites", "⏎ apply", "Esc cancel"]
          Text { required property string modelData; text: modelData; color: root.fg; opacity: 0.75; font.family: Style.fontFamily; font.pixelSize: root.fz.caption }
        }
      }
    }

    // Acknowledge the shortcut on the first frame, independently of the index
    // and image decoders. No minimum hold or animation delays the ready view.
    Item {
      anchors.fill: parent
      visible: root.opened && !root.viewReady
      Rectangle {
        anchors.fill: parent
        color: Util.alpha(Commons.Color.background, 0.22)
      }
      // Invisible picker controls must not receive clicks during preparation.
      MouseArea { anchors.fill: parent; onClicked: root.dismiss() }
      Rectangle {
        anchors {
          horizontalCenter: parent.horizontalCenter
          bottom: parent.bottom
          bottomMargin: root.sp(70)
        }
        width: openingLabel.implicitWidth + root.sp(40)
        height: root.sp(44)
        radius: root.sp(8)
        color: Commons.Color.background
        border.color: Util.alpha(Commons.Color.accent, 0.5)
        border.width: 1
        Text {
          id: openingLabel
          anchors.centerIn: parent
          text: "Opening Swatch…"
          color: Commons.Color.foreground
          font.family: Style.fontFamily
          font.pixelSize: root.fz.body
        }
      }
    }

    // Outside the stage, which is dropped behind it when an intro is playing.
    Rectangle {
      anchors.fill: parent
      color: "black"
      opacity: root.blackout
      visible: opacity > 0
    }
  }

  readonly property int thumbW: root.sp(188)
  readonly property int thumbH: root.sp(106)
  readonly property int paletteSwatchW: Math.round(root.sp(38) * Math.sqrt(root.k))
  // The label starts on the palette's right edge, leaving its usual text gap.
  readonly property int bgThumbW: paletteSwatchW * 6 - root.sp(14)
  readonly property int bgThumbH: Math.round(bgThumbW * 9 / 16)
  // Whole cards only, with a gap before the bottom theme strip. Reduce the
  // visible count on shorter screens instead of slicing through a thumbnail.
  readonly property int bgVisibleCount: Math.max(1, Math.min(3,
    selected ? selected.backgrounds.length : 1,
    Math.floor((stripArea.y - root.sp(24) - (titleBlock.y + bgArea.y) + root.sp(8))
      / (bgThumbH + root.sp(8)))))
  // Short collections need enough viewport for their end marker. Longer
  // collections reveal it naturally as the final wallpaper reaches the top.
  readonly property int bgStripH: Math.min(
    bgThumbH * bgVisibleCount + root.sp(8) * (bgVisibleCount - 1)
      + (selected && selected.backgrounds.length <= bgVisibleCount ? hiddenFooterHeight : 0),
    Math.max(bgThumbH, stripArea.y - root.sp(24) - (titleBlock.y + bgArea.y)))

  // Keep the index warm so the first open doesn't wait on a cold walk.
  Component.onCompleted: { freezeMetrics(); readPreferences(); indexProc.running = true }
}
