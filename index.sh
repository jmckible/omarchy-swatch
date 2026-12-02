#!/bin/bash
# Emit the theme index as JSON on stdout. One record per installed theme;
# a record is carried over from the cached index when its signature is
# unchanged, so a warm run is a find, a stat loop, and two jq calls. Only
# themes whose files changed pay for omarchy-theme-color.
#
# The index is an inventory, not a trust decision. The paths it records are
# names; the one consumer that decodes them (thumbs.sh — the shell itself
# never opens a theme file) re-establishes trust on the descriptor it reads.
# The bytes this script parses — two TOML files per theme, the cached index,
# the state files — arrive only through read_bounded (lib.sh).
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# One deadline for the whole run, so a pathological tree cannot hang the shell.
if [[ ${SWATCH_INDEX_WRAPPED:-0} != 1 ]] && command -v timeout >/dev/null; then
  export SWATCH_INDEX_WRAPPED=1
  exec timeout --signal=TERM --kill-after=2s 20s /bin/bash "$0" "$@"
fi
RESOLVE_BUDGET=14   # seconds; themes not resolved by then land on a later open

cache=$SWATCH_CACHE; thumbs=$SWATCH_THUMBS; index=$SWATCH_INDEX
user_themes=$HOME/.config/omarchy/themes
user_bgs=$HOME/.config/omarchy/backgrounds
stock_themes=${OMARCHY_PATH:-$HOME/.local/share/omarchy}/themes
# Where omarchy-themes-backgrounds installs the stock stills and intros. The
# same tree as $stock_themes on a packaged install; on a dev link it is the
# only place they are.
packaged_themes=${OMARCHY_PACKAGED_THEMES_PATH:-/usr/share/omarchy/themes}
state=$HOME/.local/state/omarchy/current
# With the inventory already in QML, opening only needs the live selection.
# This path does not touch the inventory, generate assets, or walk themes.
if [[ ${1:-} == --selection ]]; then
  current_theme=$(read_bounded "$state/theme.name" 256 2>/dev/null | tr -d '\n' || true)
  current_bg=$(readlink -f -- "$state/background" 2>/dev/null || true)
  (( ${#current_bg} <= MAX_PATH_BYTES )) || current_bg=""
  jq -n --arg theme "$current_theme" --arg bg "$current_bg" \
    '{currentTheme: $theme, currentBackground: $bg}'
  exit
fi
mkdir -p "$thumbs"

# Private scratch for this run: TOML snapshots and the legacy-theme conversion.
run=$(mktemp -d "${XDG_RUNTIME_DIR:-$cache}/swatch-index.XXXXXXXX") || exit 1
trap 'rm -rf -- "$run"' EXIT
rows=$run/rows; fresh=$run/fresh

# The cached index is our own output, but it lives in a writable cache dir:
# it comes in through the same bounded descriptor as everything else and
# must have the expected shape before any record is reused.
prev='{"themes":[]}'
if p=$(read_bounded "$index" "$MAX_INDEX_BYTES") && jq -e '.themes | type == "array"' <<<"$p" >/dev/null 2>&1; then
  prev=$p
fi

image_find=(-type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' -o -iname '*.gif' \))
# omarchy-theme-bg-boot-intro's extensions, in its order, less avi: m4v and mov
# are the ISO-BMFF container VIDEO_FORMATS already admits, avi is a decoder we
# decline to reach.
intro_exts=(mp4 m4v mov webm mkv)
video_find=(-type f \( -name '*.mp4' -o -name '*.m4v' -o -name '*.mov' -o -name '*.webm' -o -name '*.mkv' \))

# Inventory filter, advisory only: a directory entry is listed when it is a
# regular non-symlink file with a bounded path that resolves under one of
# the allowed roots and is not absurdly large. Nothing is decided from this;
# thumbs.sh re-verifies on the descriptor it decodes.
safe_file() {
  local f=$1 max=${2:-0} real root ok=0
  [[ -f $f && ! -L $f ]] || return 1
  (( ${#f} <= MAX_PATH_BYTES )) || return 1
  real=$(realpath -e -- "$f" 2>/dev/null) || return 1
  for root in "${ALLOWED_ROOTS[@]}"; do
    [[ -n $root && $real == "$root/"* ]] && { ok=1; break; }
  done
  (( ok )) || return 1
  (( max == 0 )) || (( $(stat -c %s -- "$f") <= max )) || return 1
  return 0
}

# layers PATH SRC: the directories omarchy-theme-set stages for this theme,
# lowest priority first, one per line. It copies the stock theme, fills gaps
# from the packaged stills (cp --update=none), then lays a user theme of the
# same name over both -- so a user theme shadowing a stock one shows the
# desktop the union of their backgrounds and intros, the user's file winning a
# name. On a packaged install the first two are one directory.
layers() {
  local path=$1 src=$2 name=${1##*/} d r
  local -A seen=()
  local -a cands=("$packaged_themes/$name" "$stock_themes/$name")
  [[ $src == user ]] && cands+=("$path")
  for d in "${cands[@]}"; do
    [[ -d $d ]] && r=$(realpath -e -- "$d" 2>/dev/null) || continue
    [[ -n ${seen[$r]:-} ]] && continue
    seen[$r]=1; printf '%s\n' "$d"
  done
}

sig() {
  local d=$1 src=$2 l f u=$user_bgs/${1##*/}
  {
    echo v10   # record schema version: bump when resolve() output changes
    stat -Lc '%Y' -- "$d"
    [[ -d $u ]] && stat -c 'ubg:%Y' -- "$u"
    # A clip added to or replaced in any intros/ dir has to invalidate the
    # record that omits it.
    [[ -d $u/intros ]] && stat -c 'uin:%Y' -- "$u/intros"
    while IFS= read -r l; do
      echo "layer:$l"
      [[ -d $l/backgrounds ]] && stat -c 'bg:%Y' -- "$l/backgrounds"
      [[ -d $l/backgrounds/intros ]] && stat -c 'in:%Y' -- "$l/backgrounds/intros"
      for f in colors.toml shell.toml alacritty.toml preview.png preview.jpg preview.jpeg preview.webp; do
        [[ -e $l/$f ]] && stat -c "$f:%s:%Y" -- "$l/$f"
      done
    done < <(layers "$d" "$src")
  } 2>/dev/null | paste -sd,
}

# Files directly inside a directory: no symlinks followed, at most
# MAX_DIR_ENTRIES readdir entries considered, sorted, filtered, capped.
list_files() {
  local dir=$1 max=$2 bytes=${LIST_BYTES:-$MAX_IMAGE_BYTES}; shift 2
  [[ -d $dir ]] || return 0
  find -H "$dir" -mindepth 1 -maxdepth 1 "$@" -print0 2>/dev/null | head -z -n "$MAX_DIR_ENTRIES" | sort -z |
    while IFS= read -r -d '' f; do safe_file "$f" "$bytes" && printf '%s\n' "$f"; done | head -n "$max"
}

# One cache key per image, from its path and stat, so a replaced file gets
# new derivatives. thumbs.sh names bg-<key>.jpg and stage-<key>-WxH.jpg by it.
image_key() { printf '%s\t%s' "$1" "$(stat -c '%s:%Y' -- "$1" 2>/dev/null)" | md5sum | cut -c1-16; }

# Stage size: the largest connected monitor, in physical pixels. (Qt rounds
# devicePixelRatio under fractional scaling, so the QML side cannot know this.)
# Compositor output is a producer like any other — deadline, byte ceiling,
# shape and range check — or a sane default.
stage_size() {
  local out w h
  out=$(timeout 3s hyprctl monitors -j 2>/dev/null | head -c 65536)
  read -r w h < <(jq -r 'if type == "array" then
      (map(select((.width | type) == "number" and (.height | type) == "number")) | max_by(.width * .height) // {}
       | "\(.width // 0 | floor) \(.height // 0 | floor)") else "0 0" end' <<<"$out" 2>/dev/null)
  [[ $w =~ ^[0-9]+$ && $h =~ ^[0-9]+$ ]] && (( w >= 320 && w <= 7680 && h >= 200 && h <= 4320 )) || { w=2560; h=1440; }
  printf '%s %s' "$w" "$h"
}

# Opening uses the bounded inventory already on disk, with live desktop state.
# A full inventory refresh runs separately; an absent/partial cache falls through.
if [[ ${1:-} == --cached ]] && jq -e '.version == 2 and .partial == false and (.themes | length > 0)' <<<"$prev" >/dev/null 2>&1; then
  current_theme=$(read_bounded "$state/theme.name" 256 2>/dev/null | tr -d '\n' || true)
  current_bg=$(readlink -f -- "$state/background" 2>/dev/null || true)
  if jq -e --arg name "$current_theme" '.themes | any(.name == $name)' <<<"$prev" >/dev/null 2>&1; then
    read -r stage_w stage_h < <(stage_size)
    json=$(jq --arg theme "$current_theme" --arg bg "$current_bg" --argjson w "$stage_w" --argjson h "$stage_h" \
      '.currentTheme = $theme | .currentBackground = $bg | .stageW = $w | .stageH = $h' <<<"$prev")
    if (( $(printf '%s\n' "$json" | wc -c) <= MAX_INDEX_BYTES )); then
      printf '%s\n' "$json"
      exit 0
    fi
  fi
fi

resolve() {
  local path=$1 src=$2 name=${1##*/}
  local real s colors=/dev/null shell=/dev/null preview="" pkey="" bgs bgkeys="" bgvids="" b pal n l f
  real=$(realpath -e -- "$path" 2>/dev/null) || return 0
  s=$(sig "$path" "$src")
  # Highest priority last, as theme-set lays them down.
  local -a lays=() reals=()
  while IFS= read -r l; do lays+=("$l"); reals+=("$(realpath -e -- "$l")"); done < <(layers "$path" "$src")
  (( ${#lays[@]} )) || { lays=("$path"); reals=("$real"); }
  ALLOWED_ROOTS=("${reals[@]}" "$(realpath -e -- "$user_bgs/$name" 2>/dev/null || true)")

  # top FILE: the layer that supplies FILE to the staged theme, as "index".
  top() { local i; for (( i = ${#lays[@]} - 1; i >= 0; i-- )); do [[ -e ${lays[$i]}/$1 || -L ${lays[$i]}/$1 ]] && { echo "$i"; return 0; }; done; return 1; }

  # Each TOML is read once, through one descriptor, into this run's scratch;
  # every later use (omarchy-theme-color, jq) reads that snapshot.
  local csnap=$run/$name.colors.toml ssnap=$run/$name.shell.toml i
  i=$(top colors.toml) && snapshot "${lays[$i]}/colors.toml" "$MAX_TOML_BYTES" "$csnap" "${reals[$i]}" && colors=$csnap
  i=$(top shell.toml) && snapshot "${lays[$i]}/shell.toml" "$MAX_TOML_BYTES" "$ssnap" "${reals[$i]}" && shell=$ssnap

  # Legacy alacritty-only theme: convert a snapshot in scratch, as theme-set
  # does -- only when no layer supplies a colors.toml.
  if [[ $colors == /dev/null ]] && ! top colors.toml >/dev/null; then
    local legacy=$run/$name.legacy; mkdir -p "$legacy"
    if i=$(top alacritty.toml) && snapshot "${lays[$i]}/alacritty.toml" "$MAX_TOML_BYTES" "$legacy/alacritty.toml" "${reals[$i]}"; then
      timeout 5s omarchy-theme-colors-from-alacritty "$legacy" >/dev/null 2>&1
      snapshot "$legacy/colors.toml" "$MAX_TOML_BYTES" "$csnap" && colors=$csnap
    fi
  fi

  for (( i = ${#lays[@]} - 1; i >= 0; i-- )); do
    preview=$(list_files "${lays[$i]}" 1 -iname 'preview.*' "${image_find[@]}")
    [[ -n $preview ]] && break
  done

  # merged DIR...: the files theme-set's staging leaves in one directory from
  # several, a later DIR winning a name, sorted by name as the staged dir is.
  # Extra find arguments follow a --.
  merged() {
    local -a dirs=() args=(); local d f
    while (( $# )) && [[ $1 != -- ]]; do dirs+=("$1"); shift; done
    shift; args=("$@")
    local -A by=()
    for d in "${dirs[@]}"; do
      while IFS= read -r f; do [[ -n $f ]] && by[${f##*/}]=$f; done < <(list_files "$d" "$MAX_DIR_ENTRIES" "${args[@]}")
    done
    for f in "${!by[@]}"; do printf '%s\t%s\n' "$f" "${by[$f]}"; done | sort | cut -f2-
  }

  # Backgrounds: the user's per-theme dir first, then the staged theme's own,
  # sorted -- the order theme-set cycles them in.
  local -a bgdirs=()
  for l in "${lays[@]}"; do bgdirs+=("$l/backgrounds"); done
  bgs=$( { list_files "$user_bgs/$name" "$MAX_BACKGROUNDS" "${image_find[@]}"
           merged "${bgdirs[@]}" -- "${image_find[@]}"; } | head -n "$MAX_BACKGROUNDS" )
  [[ -n $preview ]] || preview=$(head -n1 <<<"$bgs")
  [[ -n $preview ]] && pkey=$(image_key "$preview")
  while IFS= read -r b; do [[ -n $b ]] && bgkeys+="$(image_key "$b")"$'\n'; done <<<"$bgs"

  # Intros: a clip is the background it lands on, in motion, so it is found
  # per background rather than per theme. One line per background, empty where
  # there is none — position is the pairing, which is why these are not
  # filtered like $bgs is.
  #
  # Resolved exactly as omarchy-theme-bg-boot-intro resolves the clip OWE will
  # play: <the still's own dir>/intros/<stem>.<ext>, extensions in its order,
  # stills of its image types only. So a stock still never reaches a user clip
  # and a user still never inherits a theme's clip by sharing its stem, and the
  # picker never animates a background the desktop would not. A clip beside its
  # still is a looping wallpaper in stock's rotation, not an intro, and is not
  # read. Both intros dirs are inside ALLOWED_ROOTS: same list_files, same
  # ceilings, same descriptor-bound reads downstream.
  #
  # The staged theme's intros/ is merged from every layer like its stills, so
  # a theme still pairs by name across layers; the user's per-theme dir is a
  # directory of its own and pairs only within itself.
  local vk v bstem ext
  local -A uvids=() tvids=()
  while IFS= read -r v; do [[ -n $v ]] && uvids[${v##*/}]=$v; done < <(
    LIST_BYTES=$MAX_VIDEO_BYTES list_files "$user_bgs/$name/intros" "$MAX_BACKGROUNDS" "${video_find[@]}")
  local -a indirs=()
  for l in "${lays[@]}"; do indirs+=("$l/backgrounds/intros"); done
  while IFS= read -r v; do [[ -n $v ]] && tvids[${v##*/}]=$v; done < <(
    LIST_BYTES=$MAX_VIDEO_BYTES merged "${indirs[@]}" -- "${video_find[@]}" | head -n "$MAX_BACKGROUNDS")
  local vkeys=""
  while IFS= read -r b; do
    [[ -n $b ]] || continue
    bstem=${b##*/}; bstem=${bstem%.*}; vk=""
    case ${b,,} in
      *.jpg | *.jpeg | *.png | *.bmp | *.webp)
        for ext in "${intro_exts[@]}"; do
          if [[ $b == "$user_bgs/$name/"* ]]; then v=${uvids[$bstem.$ext]:-}; else v=${tvids[$bstem.$ext]:-}; fi
          [[ -n $v ]] && { vk=$v; break; }
        done ;;
    esac
    bgvids+="$vk"$'\n'
    if [[ -n $vk ]]; then vkeys+="$(image_key "$vk")"$'\n'; else vkeys+=$'\n'; fi
  done <<<"$bgs"

  # Palette via omarchy-theme-color, so legacy keys and aliases match what
  # theme-set produces: under a deadline, and a ceiling that refuses rather
  # than truncates. Values are shaped to hex colours before they reach QML.
  pal=$(timeout 5s omarchy-theme-color --file "$colors" --all 2>/dev/null | head -c $((MAX_PALETTE_BYTES + 1)))
  n=$(printf '%s' "$pal" | wc -c); (( n > MAX_PALETTE_BYTES )) && pal=""

  jq -n --arg name "$name" --arg src "$src" --arg path "$path" --arg sig "$s" \
    --arg preview "$preview" --arg previewKey "$pkey" --arg bgs "$bgs" --arg bgkeys "$bgkeys" \
    --arg bgvids "$bgvids" --arg vkeys "$vkeys" \
    --arg pal "$pal" --rawfile colors "$colors" --rawfile shell "$shell" '
    def hex: if type == "string" and test("^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$") then . else null end;
    ($pal | split("\n") | map(select(length > 0 and length <= 256) | split("\t") | select(length >= 2) | {(.[0]): .[1]}) | add // {}) as $c
    | { name: $name,
        label: ($name | split("-") | map((.[:1] | ascii_upcase) + .[1:]) | join(" ")),
        source: $src, path: $path, signature: $sig,
        mode: (if (($c.mode // "dark") | ascii_downcase) == "light" then "light" else "dark" end),
        colors: ($c | {background, foreground, accent, selection, muted, red, yellow, green, cyan, blue, magenta} | map_values(hex)),
        preview: $preview, previewKey: $previewKey,
        backgrounds: ($bgs | split("\n") | map(select(length > 0))),
        bgKeys: ($bgkeys | split("\n") | map(select(length > 0))),
        # Parallel to backgrounds, empty where a background does not move.
        # Trailing "" from the final newline is dropped, never the interior
        # blanks — those are the pairing.
        bgVideos: ($bgvids | split("\n") | .[:-1]),
        bgVideoKeys: ($vkeys | split("\n") | .[:-1]),
        colorsToml: $colors, shellToml: $shell }'
}

# 1. Walk. User dir first so it wins the name collision in step 3. A theme
#    entry may be a symlink (that is how themes get developed); its name must
#    be a plain slug.
for entry in "user:$user_themes" "stock:$stock_themes"; do
  src=${entry%%:*}; dir=${entry#*:}
  [[ -d $dir ]] || continue
  while IFS= read -r -d '' path; do
    name=${path##*/}
    valid_name "$name" && [[ -d $path ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$name" "$(sig "$path" "$src")" "$path" "$src"
  done < <(find -H "$dir" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -print0 2>/dev/null | head -z -n "$MAX_DIR_ENTRIES" | sort -z)
done | head -n "$MAX_THEMES" >"$rows"

# 2. Resolve only rows with no cached record for (name, signature), within
#    the time budget; whatever is left resolves on a later open.
partial=false
while IFS=$'\t' read -r path src; do
  [[ -n $path ]] || continue
  if (( SECONDS >= RESOLVE_BUDGET )); then partial=true; break; fi
  resolve "$path" "$src"
done < <(jq -r --rawfile rows "$rows" '
  ([.themes[]? | {key: "\(.name)\t\(.signature)", value: true}] | from_entries) as $have
  | $rows | split("\n") | map(select(length > 0) | split("\t")) | unique_by(.[0])
  | map(select($have["\(.[0])\t\(.[1])"] | not) | "\(.[2])\t\(.[3])") | .[]' <<<"$prev") >"$fresh"

# 3. Merge in walk order, flag shadowed names, add session state. The result
#    is held in memory, size-checked against the ceiling the readers apply,
#    then published through an exclusively created sibling and a rename.
current_theme=$(read_bounded "$state/theme.name" 256 2>/dev/null | tr -d '\n' || true)
current_bg=$(readlink -f -- "$state/background" 2>/dev/null || true)
read -r stage_w stage_h < <(stage_size)
json=$(jq -n --rawfile rows "$rows" --slurpfile prev <(printf '%s' "$prev") --slurpfile fresh "$fresh" \
      --arg thumbs "$thumbs" --argjson partial "$partial" --argjson stageW "$stage_w" --argjson stageH "$stage_h" \
      --arg currentTheme "$current_theme" --arg currentBackground "$current_bg" '
  (($prev[0].themes + $fresh) | map({key: "\(.name)\t\(.signature)", value: .}) | from_entries) as $rec
  | ($rows | split("\n") | map(select(length > 0) | split("\t"))) as $all
  | ($all | map(.[0]) | group_by(.) | map(select(length > 1) | .[0])) as $dupes
  | { version: 2,
      thumbsDir: $thumbs,
      stageW: $stageW, stageH: $stageH,
      partial: $partial,
      currentTheme: $currentTheme,
      currentBackground: $currentBackground,
      themes: ($all | unique_by(.[0])
        | map(. as $r | $rec["\($r[0])\t\($r[1])"] | select(. != null)
              | . + { shadowsStock: ($dupes | index($r[0]) != null) })) }')
n=$(printf '%s' "$json" | wc -c)
if [[ -z $json ]] || (( n > MAX_INDEX_BYTES )); then
  jq -n --arg thumbs "$thumbs" --argjson stageW "$stage_w" --argjson stageH "$stage_h" '{version: 2, thumbsDir: $thumbs, stageW: $stageW, stageH: $stageH, partial: false, currentTheme: "", currentBackground: "", themes: [], error: "index exceeds ceiling"}'
  exit 0
fi
if out=$(mktemp "$cache/index.XXXXXXXX"); then
  printf '%s\n' "$json" >"$out" && mv -f -- "$out" "$index" || rm -f -- "$out"
fi
printf '%s\n' "$json"
