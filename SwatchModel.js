// Pure functions over the index. No QML here so `node test/model.test.js` can
// cover them.
.pragma library

function norm(s) { return String(s || "").toLowerCase() }

// Subsequence match: the typed characters appear in order, gaps allowed, so
// "catl" finds "catppuccin-latte". A substring hit is the gapless case.
function fuzzy(haystack, needle) {
  var i = 0
  for (var j = 0; j < haystack.length && i < needle.length; j++)
    if (haystack[j] === needle[i]) i++
  return i === needle.length
}

function matches(theme, text, mode) {
  if (mode === "dark" && theme.mode !== "dark") return false
  if (mode === "light" && theme.mode !== "light") return false
  if (mode === "installed" && theme.source !== "user") return false
  if (mode === "stock" && theme.source !== "stock") return false
  if (!text) return true
  var needle = norm(text)
  return fuzzy(norm(theme.name), needle) || fuzzy(norm(theme.label), needle)
}

function filter(themes, text, mode) {
  var out = []
  for (var i = 0; i < themes.length; i++) if (matches(themes[i], text, mode)) out.push(themes[i])
  return out
}

// Search spans the collection; saved browsing filters resume when it clears.
function browse(themes, text, mode, favoritesOnly) {
  if (text) return filter(themes, text, "all")
  var collection = favoritesOnly ? themes.filter(function(theme) { return theme.favorite }) : themes
  return filter(collection, "", mode)
}

// Personal choices project the index without changing its cached records. All
// background arrays are projected together so video/still pairing survives.
function backgroundId(path) {
  return (String(path).indexOf("/omarchy/backgrounds/") !== -1 ? "extra:" : "theme:") + baseName(path)
}

function isHidden(preferences, name, path) {
  var map = preferences.hidden || {}
  var hidden = Object.prototype.hasOwnProperty.call(map, name) ? map[name] : []
  return hidden.indexOf(backgroundId(path)) !== -1
}

function curate(themes, preferences, favoritesOnly, showHidden) {
  var favorites = preferences.favorites || []
  var result = []
  for (var i = 0; i < themes.length; i++) {
    var theme = themes[i]
    if (favoritesOnly && favorites.indexOf(theme.name) === -1) continue
    var row = Object.assign({}, theme)
    row.favorite = favorites.indexOf(theme.name) !== -1
    var hiddenMap = preferences.hidden || {}
    var hidden = Object.prototype.hasOwnProperty.call(hiddenMap, theme.name) ? hiddenMap[theme.name] : []
    if (!hidden.length) { result.push(row); continue }
    var indices = []
    var backgrounds = theme.backgrounds || []
    for (var j = 0; j < backgrounds.length; j++)
      if (showHidden || !isHidden(preferences, theme.name, backgrounds[j])) indices.push(j)
    // Upstream can remove the only unhidden wallpaper; keep a usable fallback.
    if (!indices.length && backgrounds.length) indices.push(0)
    ;["backgrounds", "bgKeys", "bgVideos", "bgVideoKeys"].forEach(function(field) {
      row[field] = indices.map(function(index) { return (theme[field] || [])[index] || "" })
    })
    if (!showHidden && isHidden(preferences, theme.name, theme.preview)) {
      row.preview = row.backgrounds[0] || ""
      row.previewKey = row.bgKeys[0] || ""
    }
    row.hiddenCount = backgrounds.filter(function(path) { return isHidden(preferences, theme.name, path) }).length
    result.push(row)
  }
  return result
}

var MODES = ["all", "dark", "light", "installed", "stock"]

function nextMode(mode) {
  var i = MODES.indexOf(mode)
  return MODES[(i + 1) % MODES.length]
}

function indexOf(rows, name) {
  for (var i = 0; i < rows.length; i++) if (rows[i].name === name) return i
  return -1
}

function findByName(themes, name) {
  var i = indexOf(themes, name)
  return i === -1 ? null : themes[i]
}

function clamp(i, n) {
  if (n <= 0) return -1
  return Math.max(0, Math.min(n - 1, i))
}

function wrap(i, n) {
  if (n <= 0) return -1
  return ((i % n) + n) % n
}

// Whether a request to the image picker is for a theme. A direct summon of
// Swatch names no source, and at most a `dir` to answer in (pick.sh); every
// other caller says which images it wants.
function isThemeRequest(args) {
  if (args.source) return args.source === "themes"
  return !(args.imageDirs || args.imageRows || args.selectionFile || args.doneFile)
}

// Where a view chasing `target` gets to after `dt` seconds: a fixed share of
// the gap per unit of time, so the frame rate does not change the motion. A
// stalled frame counts as 50 ms, or the slide would be over before it is seen.
var CHASE_SECONDS = 0.07
function chase(pos, target, dt) {
  var gap = target - pos
  if (Math.abs(gap) < 0.0004) return target
  return pos + gap * (1 - Math.exp(-Math.min(dt, 0.05) / CHASE_SECONDS))
}

// Steps in a wheel turn, given what earlier turns left over. A notch is 120, and
// turning down or right goes forward. Turning back starts afresh.
function wheel(rest, delta) {
  var sum = (rest * -delta < 0 ? 0 : rest) - delta
  var steps = sum < 0 ? Math.ceil(sum / 120) : Math.floor(sum / 120)
  return { steps: steps, rest: sum - steps * 120 }
}

// How far to move the picture of a panel `off` places from the view, so that it
// travels slower than its seams and reads as lying behind them. It leans the way
// its panel sits, which never uncovers the picture's edge while the seams are in
// place; while they open mid-slide it could, so it stops at what the panel
// shows, `left` to `right` on a screen of `width`.
var PARALLAX = 0.18
function parallax(off, left, right, width) {
  var want = PARALLAX * width * Math.min(1, Math.abs(off))
  if (off > 0) return Math.min(want, Math.max(0, left))
  if (off < 0) return -Math.min(want, Math.max(0, width - right))
  return 0
}

// The position item `index` of a pool of `count` holds while the view is
// around `base`. Moving base by one moves one item, end to end.
function poolSeam(index, base, count) {
  var first = base - (count - 1) / 2
  return first + wrap(index - first, count)
}

// What stands (a key, a theme) at every position a pool reaching `reach` either side of the view
// can ask for between `pos` and `target`. Positions short of the target keep
// what they had: the view has yet to pass them, and a jump or a background
// step means the list no longer says what they were showing.
function stagePlaces(previous, pos, target, reach, valueFor) {
  var near = Math.round(pos), way = target - pos, out = {}
  for (var v = Math.min(near, target) - reach; v <= Math.max(near, target) + reach; v++) {
    var trailing = (v - target) * way < 0
    out[v] = trailing && previous[v] !== undefined ? previous[v] : valueFor(v - target)
  }
  return out
}

// Background path for a theme at bgIndex; falls back to the preview image.
// This is the theme's file — used to match the current background and to
// hand to omarchy-theme-bg-set, never to load pixels from.
function backgroundAt(theme, bgIndex) {
  if (!theme) return ""
  var bgs = theme.backgrounds || []
  if (bgs.length === 0) return theme.preview || ""
  return bgs[clamp(bgIndex, bgs.length)]
}

// Where the desktop's current background sits in a theme's list. The current
// background link points into the staged copy omarchy-theme-set makes
// (~/.local/state/omarchy/current/theme/backgrounds/x.jpg), not at the source
// file this index lists, so an exact path only matches a background the user
// set themselves through omarchy-theme-bg-set. The copy keeps the file name, so
// that is the fallback -- without it the picker opens on the theme's first
// wallpaper while the desktop is showing its fourth.
function backgroundIndexOf(theme, path) {
  var bgs = theme && theme.backgrounds ? theme.backgrounds : []
  if (!path || bgs.length === 0) return -1
  var exact = bgs.indexOf(path)
  if (exact !== -1) return exact
  // Stock background controls can put the animated alternative on the desktop.
  // Restore its paired still selection so applying it returns to a static image.
  var videos = theme.bgVideos || []
  exact = videos.indexOf(path)
  if (exact !== -1 && exact < bgs.length) return exact
  var base = baseName(path)
  for (var i = 0; i < bgs.length; i++) if (baseName(bgs[i]) === base) return i
  for (var j = 0; j < bgs.length; j++) if (videos[j] && baseName(videos[j]) === base) return j
  return -1
}

function baseName(path) {
  var s = String(path || "")
  return s.slice(s.lastIndexOf("/") + 1)
}

// Cache key of that same image. Every pixel the overlay shows comes from a
// derivative thumbs.sh produced under this key.
function keyAt(theme, bgIndex) {
  if (!theme) return ""
  var keys = theme.bgKeys || []
  if (keys.length === 0) return theme.previewKey || ""
  return keys[clamp(bgIndex, keys.length)] || ""
}

function thumbPath(dir, key) { return dir && key ? dir + "/bg-" + key + ".jpg" : "" }
function stagePath(dir, key, w, h) { return dir && key && w > 0 && h > 0 ? dir + "/stage-" + key + "-" + w + "x" + h + ".jpg" : "" }

// The animated alternative of the background at bgIndex, or "" when that
// background does not move. bgVideoKeys is parallel to backgrounds, with a
// blank at every still-only position -- so a miss is a blank entry, not a
// short array, and the index is never shifted by earlier misses.
function videoKeyAt(theme, bgIndex) {
  if (!theme) return ""
  var keys = theme.bgVideoKeys || []
  if (keys.length === 0) return ""
  var i = clamp(bgIndex, keys.length)
  return i === -1 ? "" : (keys[i] || "")
}

function videoPath(dir, key) { return dir && key ? dir + "/vid-" + key + ".mp4" : "" }

// Whether a background has an animated alternative at all. The QML asks this
// before arming the dwell timer, so a still-only background costs nothing.
function hasVideo(theme, bgIndex) { return videoKeyAt(theme, bgIndex) !== "" }

function ansi(theme) {
  var c = theme && theme.colors ? theme.colors : {}
  return [c.red, c.yellow, c.green, c.cyan, c.blue, c.magenta].map(function(x) { return x || "#808080" })
}

if (typeof module !== "undefined") {
  module.exports = { isThemeRequest: isThemeRequest, browse: browse, curate: curate, backgroundId: backgroundId, isHidden: isHidden, matches: matches, filter: filter, nextMode: nextMode, indexOf: indexOf, findByName: findByName, clamp: clamp, wrap: wrap, chase: chase, wheel: wheel, parallax: parallax, poolSeam: poolSeam, stagePlaces: stagePlaces, backgroundAt: backgroundAt, backgroundIndexOf: backgroundIndexOf, keyAt: keyAt, thumbPath: thumbPath, stagePath: stagePath, videoKeyAt: videoKeyAt, videoPath: videoPath, hasVideo: hasVideo, ansi: ansi, MODES: MODES }
}
