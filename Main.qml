import QtQuick
import Quickshell
import qs.Commons
import "SwatchModel.js" as Model

// Swatch stands in for omarchy.image-picker (`clonedFrom` in the manifest), so
// everything that asks the shell for that plugin arrives here: the theme
// hotkeys and menu row, but also the wallpaper picker and any command's image
// menu. Swatch answers for themes. The rest go to the stock picker, loaded from
// Omarchy's own tree and untouched.
Item {
  id: main

  // Injected by the shell's Loader.
  property var shell: null
  property var manifest: null
  property string omarchyPath: Quickshell.env("OMARCHY_PATH") || ""

  readonly property bool opened: swatch.opened || (stock.item !== null && stock.item.opened === true)

  function open(payloadJson) {
    var args = {}
    try { args = JSON.parse(payloadJson || "{}") || {} } catch (e) { args = {} }
    if (!Model.isThemeRequest(args)) {
      if (swatch.opened) swatch.close()
      waiting = waiting.concat([{ payload: payloadJson, doneFile: String(args.doneFile || "") }])
      stock.active = true
      deliver()
      return
    }
    if (stock.item && stock.item.opened) stock.item.close()
    // The stock hotkey summons, it does not toggle; a second press still closes.
    if (swatch.opened && args.source === "themes") {
      if (!swatch.applying) swatch.dismiss()
      return
    }
    swatch.open(payloadJson)
  }

  function close() {
    waiting = []
    if (swatch.opened) swatch.close()
    if (stock.item) stock.item.close()
  }

  // Requests that arrived before the stock picker finished loading.
  property var waiting: []
  function deliver() {
    if (!stock.item) return
    var requests = waiting
    waiting = []
    for (var i = 0; i < requests.length; i++) stock.item.open(requests[i].payload)
  }

  // A command that opened an image menu sits waiting for its done file, so a
  // picker that cannot load has to answer it: an empty choice, a cancel.
  function refuse() {
    var requests = waiting
    waiting = []
    for (var i = 0; i < requests.length; i++)
      if (requests[i].doneFile) Quickshell.execDetached([swatch.scriptPath("apply.sh"), "--done", requests[i].doneFile])
    if (requests.length) Util.notify("Omarchy's image picker did not load", "Swatch passes wallpaper and image menus on to it. Update Swatch, or disable it to get the stock pickers back.")
  }

  Loader {
    id: stock
    active: false
    asynchronous: true
    source: main.omarchyPath ? Util.fileUrl(main.omarchyPath + "/shell/plugins/image-picker/ImagePicker.qml") : ""
    onLoaded: { item.omarchyPath = main.omarchyPath; main.deliver() }
    onStatusChanged: if (status === Loader.Error) {
      console.warn("swatch: the stock image picker failed to load from", source)
      main.refuse()
      // Off again, so the next request tries afresh.
      Qt.callLater(function() { stock.active = false })
    }
  }
  // Early enough that the wallpaper hotkey does not wait for it, late enough to
  // stay out of the shell's own start.
  Timer { interval: 4000; running: true; onTriggered: if (stock.source != "") stock.active = true }

  Swatch {
    id: swatch
    shell: main.shell
    manifest: main.manifest
    omarchyPath: main.omarchyPath
  }

  // `omarchy-shell shell call jmckible.swatch <probe> ''` reaches only this item.
  function curationStatus() { return swatch.curationStatus() }
  function introStatus() { return swatch.introStatus() }
  function seamStatus() { return swatch.seamStatus() }
  function stockStatus() { return JSON.stringify({ loaded: stock.item !== null, open: stock.item !== null && stock.item.opened === true, waiting: waiting.length }) }
  function videoStatus() { return swatch.videoStatus() }
}
