# Swatch

> **Swatch is retired.** When I started using Omarchy early on, I could tell the first thing people gravitated to was the joy of switching themes. I found the default theme picker and background selector lacking, so I made Swatch.
>
> Omarchy has kept pushing forward, and I'm happy to see 4.7 shaping up to make themes and the selector even better. So I'm glad to leave my work behind in favor of what the Omarchy community is building together.

A theme picker for [Omarchy](https://omarchy.org) that tries the theme on.

The candidate's wallpaper takes the stage between two slanted seams, with a sliver of the theme on either side. It sits exactly where your desktop will put it, so pressing `Enter` just slides the seams off the edges and leaves the wallpaper in place. The shell — bar, menus, notifications, the picker itself — retints to its palette as you scrub, so what you land on is already wearing the theme. A filmstrip running through a fixed gate shows the rest of the collection.

Built to stay instant at any collection size: an incremental index of every `colors.toml`, cards painted from the palette before any image decodes, a recycled filmstrip, and only a handful of screen-size wallpapers resident at once.

The slanted stage, its motion and its parallax owe a lot to [Slant](https://github.com/bjarneo/slant) by [bjarneo](https://github.com/bjarneo), a full-screen picker for themes and wallpapers. So does the way Swatch stands in for the stock picker.

Plugin id `jmckible.swatch`. MIT. Not affiliated with Omarchy or 37signals.

<p align="center"><img src="docs/screenshots/demo.gif" alt="Themes sliding past between slanted seams, a search, two backgrounds, then Enter opening the seams onto the desktop" width="900"></p>
<p align="center"><sub>The moving wallpapers are animated backgrounds: a still with a moving version of itself. These are Omarchy's stock intros, by <a href="https://x.com/yamzeight">@yamzeight</a>, and are not included in this repo. How it works, and why it is a property of the background rather than of the theme: <a href="docs/animated-backgrounds.md">docs/animated-backgrounds.md</a>.</sub></p>

| Preview | Backgrounds | Search |
|---|---|---|
| [![Swatch previewing Ethereal, with the neighbouring themes showing past the seams](docs/screenshots/hero.webp)](docs/screenshots/hero.webp) | [![Tokyo Night's backgrounds as a vertical filmstrip](docs/screenshots/backgrounds.webp)](docs/screenshots/backgrounds.webp) | [![A search narrowing the strip to two themes](docs/screenshots/filter.webp)](docs/screenshots/filter.webp) |

## Install

```sh
omarchy plugin add https://github.com/jmckible/omarchy-swatch.git --enable
```

That replaces the stock theme picker: the theme hotkeys (`Super+Shift+Ctrl+Space`, `Super+Ctrl+T`) and _Appearance > Theme > Choose_ open Swatch, and pressing the hotkey again closes it. Omarchy uses one plugin for themes, wallpapers and other commands' image menus, so Swatch passes everything but themes on to the stock picker. Only one plugin can stand in for it at a time.

**Updating from before 0.7:** Swatch used to sit beside the stock theme picker, and now replaces it as soon as you update. Delete the `"appearance.theme"` line you added to `~/.config/omarchy/extensions/omarchy-menu.jsonc`. It still works, but it hides Install, Update and Remove under _Appearance > Theme_.

Tested with Omarchy 4.6. If your hotkey still opens the stock picker, add that line instead:

```jsonc
"appearance.theme": {"icon":"󰸌","label":"Theme","aliases":["theme","themes"],"action":"omarchy-shell shell toggle jmckible.swatch"},
```

`omarchy plugin disable jmckible.swatch` brings the stock picker back. Swatch never edits your desktop configuration or theme files.

Requires `jq`, `vips` and `python3` (all ship with Omarchy). Wallpaper previews are cached under `~/.cache/omarchy/swatch/` at the size of your largest monitor — roughly 1 MB per background at 1440p, 2 MB at 4K — and pruned as themes come and go.

## Keys

| Key | Action |
|---|---|
| `←` `→` or `h` `l` | Previous / next theme (the seams slide) |
| `↑` `↓` or `k` `j` | Previous / next background (wipes in place) |
| `PgUp` `PgDn` `Home` `End` | Jump |
| `Space` or `/` | Enter text search (or click the search field) |
| `Enter` / double-click | Apply (`omarchy theme set`, plus `bg set` if you picked a background) |
| `Esc` | In search: clear and return to navigation. Otherwise: cancel and revert the preview. |

Swatch opens in navigation mode. In search mode, letters (including `hjkl`) and spaces enter text; arrow keys still navigate results. In navigation mode, `f` stars a theme and `Ctrl+F` toggles Favorites. During search, `f` types normally and `Ctrl+F` is inactive.

Scroll the filmstrip with the wheel; click a card to select it, or a sliver at either edge of the stage to go to that theme. With Hyprland's animations turned off, Swatch cuts instead of sliding and leaves clips on their stills.

## Personal collection (proof of concept)

- **Favorite theme** (`f` in navigation mode) stars the selected theme. **Favorites** (`Ctrl+F` in navigation mode) toggles favorites-only browsing. A muted Favorites label inside the search field indicates that the filter is active. The star beside a theme name marks that individual theme.
- **Hide background** (`Delete`) hides the selected wallpaper in Swatch. **Undo hide** (`Ctrl+Z`) restores the last hidden wallpaper. A small, noninteractive eye-off marker at the end of the background list shows how many are hidden. It scrolls with the list. Press `Ctrl+H` to reveal or collapse hidden backgrounds. Hidden thumbnails are muted and carry an eye-off badge; select one for a full preview and press `Delete` in navigation mode to restore it.

Swatch opens with Favorites enabled when the current theme is a favorite; otherwise it opens with the full collection. You can toggle Favorites freely while browsing. Typing searches all themes, temporarily bypassing Favorites. The field shows All themes while searching; clearing the search restores Favorites. Hidden-background preferences stay in effect.

Hiding affects Swatch only: Omarchy's own background picker and cycling commands still see the original files. The last visible background cannot be hidden. If a theme update removes all remaining visible backgrounds, Swatch shows its first remaining background as a fallback, which can be restored through the same control.

Favorites and hidden backgrounds survive restarts and cache clearing. They are stored in `~/.local/state/omarchy/swatch/preferences.json` (`$XDG_STATE_HOME` is honored). Background choices follow the theme slug and filename, with separate identities for theme backgrounds and user-added backgrounds; renaming a file makes it a new choice. Corrupt or unsafe preference files are refused and left untouched; the picker remains usable and reports the error. Theme files and desktop configuration are never modified by collection actions.

Browse additional themes at [Omarchy Themes](https://omarchythemes.com/). Theme hiding/archiving and installation inside the picker are outside this proof of concept.

## Scripting

`pick.sh` opens Swatch and prints the chosen theme name without applying it, the same contract as `omarchy-theme-switcher`:

```sh
theme=$(~/.config/omarchy/plugins/jmckible.swatch/pick.sh) && omarchy theme set "$theme"
```

## How it works

- `index.sh` walks `~/.config/omarchy/themes` and the stock themes, resolves each `colors.toml` through `omarchy-theme-color` (so legacy keys and aliases match what `theme set` produces), and writes `~/.cache/omarchy/swatch/index.json`. Records are reused when a theme's signature (dir mtime + `colors.toml`/`shell.toml`/preview stat) is unchanged; only changed themes are re-resolved.
- `thumbs.sh` makes, for every wallpaper the index names, a stage copy at your largest monitor's size (never upscaled) and a 640×360 filmstrip thumb. It runs on every open and does nothing when nothing is missing. The shell shows only these copies — it never opens a theme's own image file — which is also why webp wallpapers preview without `qt6-imageformats`.
- Live preview is the same call `omarchy theme set` makes over IPC (`shell applyTheme`) — shell-only, reverted on cancel, never written to disk. Terminal palettes and Hyprland borders change on apply, not during preview.
- Themes are treated as untrusted input. Every theme file the plugin reads is opened exactly once, without following symlinks, and verified on that descriptor (regular file, size ceiling, inside the theme's directory) before its bytes go anywhere; a file that grows past the ceiling is refused, not truncated. Images are decoded only from such a snapshot, single-threaded under a timeout and memory limit, at most four at a time, after a header check (loader allowlist, 50 MP). Ceilings: 32 KB TOML, 64 MB images, 200 backgrounds, 512 themes, 8 MB index. Image and index writes go to `~/.cache/omarchy/swatch/`, through exclusively created temp files. Applying a theme whose wallpaper has an intro also records that wallpaper as the theme's remembered background — the file `omarchy theme set` itself keeps under `~/.local/state/omarchy/theme-backgrounds/` — which is how the switch is handed to Omarchy without it picking a different one. Personal choices are saved separately as described in Personal collection.
- Intros: Omarchy pairs a wallpaper with a clip of the same name in an `intros/` folder beside it — `backgrounds/0-winding-road.webp` and `backgrounds/intros/0-winding-road.mp4` — and plays it once at login and whenever that wallpaper comes on. Swatch reads the same pairing, by the same rule: rest on such a wallpaper and its intro plays in the preview; press Enter and Omarchy plays it on the desktop too, as the stock pickers would — including when you only change the background of the theme you are already using (`omarchy theme bg intro disable`, or turning animations off, skips it everywhere). For your own, put the still in `~/.config/omarchy/backgrounds/<theme>/` and the clip in its `intros/`. Clips are transcoded into the cache like every other derivative — the shell never plays a theme's own file — and audio is dropped. Without `qt6-multimedia` the picker shows stills and nothing else changes. More: [docs/animated-backgrounds.md](docs/animated-backgrounds.md).

## Remove

```sh
omarchy plugin remove jmckible.swatch --yes
```

The stock picker comes back by itself; delete the `"appearance.theme"` line from `~/.config/omarchy/extensions/omarchy-menu.jsonc` if you ever added one. Optionally remove the cache at `~/.cache/omarchy/swatch/`. Personal choices remain in `~/.local/state/omarchy/swatch/` (or `$XDG_STATE_HOME/omarchy/swatch/`); optionally remove that directory too.

## Develop

```sh
ln -s "$PWD" ~/.config/omarchy/plugins/jmckible.swatch
omarchy-shell shell rescanPlugins && omarchy plugin enable jmckible.swatch
./index.sh | jq '.themes | length'
node test/model.test.js
python3 test/preferences.test.py
bash test/hostile.sh      # index/thumbs against a hostile theme collection, in an isolated HOME
```

After editing QML, `omarchy restart shell`. The shell's plugin hot-reload re-mounts the cached component (the engine has no `Qt.clearComponentCache`), so edits don't land without a restart. Scripts are read fresh every open.

Bump the `echo vN` line in `sig()` whenever `resolve()`'s record shape changes; that's what invalidates cached records.
