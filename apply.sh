#!/bin/bash
# The overlay's only writes and its only hand-off to Omarchy, argv in, nothing
# composed into a shell string.
#
#   apply.sh <theme> [background]   apply, pinning the background that was shown
#   apply.sh --pick <dir> [theme]   answer pick.sh: selection (if any) and done
#   apply.sh --warm <background>   have its intro decoded before Enter
#   apply.sh --done <file>          cancel an image menu nobody could open
set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
PATH="${OMARCHY_PATH:-$HOME/.local/share/omarchy}/bin:$PATH"

if [[ ${1:-} == --pick ]]; then
  dir=${2:-}; name=${3:-}
  [[ -n $dir ]] || exit 1
  # pick.sh made the directory with mktemp -d (0700). Both files are created
  # exclusively (noclobber → O_EXCL), so nothing planted there can redirect them.
  set -C
  if [[ -n $name ]] && valid_name "$name"; then printf '%s\n' "$name" >"$dir/selection"; fi
  : >"$dir/done"
  exit 0
fi

if [[ ${1:-} == --done ]]; then
  # The caller's own mktemp -d, as above, and the same exclusive create.
  [[ ${2:-} == /* ]] || exit 1
  set -C
  : >"$2"
  exit
fi

warm=; [[ ${1:-} == --warm ]] && { warm=1; set -- warm "${2:-}"; }
name=${1:-}; bg=${2:-}
valid_name "$name" || exit 1

# omarchy-theme-set keeps one remembered background per theme, and this is the
# only place outside it that writes one. Same shape it writes (a path and a
# newline), one file per validated theme name, temp sibling + rename.
ostate=$HOME/.local/state/omarchy
remember() {
  local dir=$ostate/theme-backgrounds tmp
  valid_name "$1" && [[ $2 == /* ]] || return 1
  mkdir -p -- "$dir" && tmp=$(mktemp "$dir/.swatch.XXXXXXXX") || return 1
  printf '%s\n' "$2" >"$tmp" && mv -f -- "$tmp" "$dir/$1" || { rm -f -- "$tmp"; return 1; }
}

prev=$(cat "$ostate/current/theme.name" 2>/dev/null)
old=$(readlink -f "$ostate/current/background" 2>/dev/null)

# Does the chosen background have an intro the desktop would play? The
# conditions omarchy-theme-set checks, and its own resolver for the clip, so
# this cannot disagree with what it does. An Omarchy without intros has no
# resolver and answers no.
intro_plays() {
  [[ -n $bg && $bg == /* ]] || return 1
  [[ ! -f $ostate/toggles/background-intros-off ]] || return 1
  [[ $(timeout 2 hyprctl -j getoption animations:enabled 2>/dev/null | jq -r '.bool' 2>/dev/null) == true ]] || return 1
  [[ -n $(timeout 2 omarchy-theme-bg-boot-intro --resolve-only "$bg" 2>/dev/null) ]]
}

# Is the chosen background the one on screen? The link names a staged copy
# when stock set it (current/theme/backgrounds/<file>), the source path when we
# did, so a staged copy of the same file name counts.
showing() {
  local cur; cur=$(readlink -f -- "$ostate/current/background" 2>/dev/null) || return 1
  [[ $cur == "$(readlink -f -- "$bg")" ]] && return 0
  [[ ${cur%/*} == "$(readlink -f -- "$ostate/current/theme" 2>/dev/null)/backgrounds" && ${cur##*/} == "${bg##*/}" ]]
}

# Resting on a wallpaper whose intro Enter would play: OWE starts its renderer
# and decodes the clip offscreen, as the stock picker has it do. The theme switch
# then plays a staged copy, which OWE knows for the same clip. OWE opens the
# file, not the shell, and lets it go by itself if Enter never comes.
if [[ -n $warm ]]; then
  ! showing && intro_plays || exit 0
  clip=$(timeout 2 omarchy-theme-bg-boot-intro --resolve-only "$bg" 2>/dev/null)
  timeout 5 owe intro-prepare "$clip" >/dev/null 2>&1
  exit 0
fi

# The background on, at once, with the link moved to it. The instant swap
# first: the overlay lifts its black on the link landing, and the shell's own
# 420 ms reveal would still be running at that point -- caught half-finished
# under a cover that has just come off. setInstant leaves nothing to catch. If
# the IPC is not answered this degrades to the animated reveal.
#
# omarchy-theme-bg-set up to 4.5 linked and then asked for `background set`,
# which early-returned on a path already current. From 4.6 it hands the change
# to the shell's switchBackground, which moves the link itself -- and does
# nothing at all for a path setInstant already made current. Left there, the
# link would still name the outgoing theme's staged copy, which theme-set is
# about to delete: the overlay would sit out its landing deadline and the next
# shell start would find no wallpaper. So link it the way bg-set's own
# fallback does when the shell does not.
set_now() {
  local link=$ostate/current/background
  timeout 2 omarchy-shell -q background setInstant "$bg" >/dev/null 2>&1
  omarchy-theme-bg-set "$bg" >/dev/null 2>&1 || return 1
  [[ $(readlink -f -- "$link" 2>/dev/null) == "$(readlink -f -- "$bg")" ]] || ln -nsf -- "$bg" "$link"
}

# The theme already in place: what changed is the background, and that is
# omarchy-theme-bg-set's to do. From Omarchy 4.6 it plays the background's
# intro under the shell's cover, as stock does for any background change, so
# hand it over whole -- running omarchy-theme-set as well would restart the
# terminals and reload Hyprland, which pauses the clip.
if [[ -n $prev && $prev == "$name" ]]; then
  [[ -n $bg && $bg == /* ]] && ! showing || exit 0
  intro_plays && exec omarchy-theme-bg-set "$bg"
  set_now; exit 0
fi

# An intro is stock's to play: it holds a cover, starts OWE on the first frame,
# fades the cover out once the clip is moving, and reloads Hyprland only after
# playback. None of that runs under OMARCHY_THEME_SKIP_BACKGROUND, so here the
# background is not set first. It is pinned instead, through the memory
# choose_theme_background() reads for a theme being switched *to*. The overlay
# holds its black until the shell's cover is gone (see land.sh).
if intro_plays && remember "$name" "$bg"; then
  exec omarchy-theme-set "$name"
fi

# Otherwise the background goes on first, and omarchy-theme-set is told to leave
# it alone. Left to itself it picks its own: choose_theme_background() cycles to
# whatever follows the current link, which is not the wallpaper the picker was
# showing -- and setting the right one afterwards swaps the wallpaper a second
# time, seconds later, once the retint hooks and cache warmups it runs first
# have finished. One swap, the one that was previewed, while the overlay still
# covers it.
#
# If a future omarchy drops the variable this degrades to that older two-swap
# behaviour rather than breaking, and a background that has since gone away
# leaves the stock choice in charge.
if [[ -n $bg && $bg == /* ]] && set_now; then
  export OMARCHY_THEME_SKIP_BACKGROUND=1
fi
omarchy-theme-set "$name"; rc=$?

# omarchy-theme-set remembers the outgoing theme's background from the current
# link, which the line above already moved -- so it filed the incoming theme's
# wallpaper under the outgoing theme, and the next stock switch back would land
# on it. Put back what that theme was actually showing.
if [[ -n $prev && $prev != "$name" && -f $old ]]; then
  remember "$prev" "$old"
fi
exit $rc
