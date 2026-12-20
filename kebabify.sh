#!/usr/bin/env bash
#
# kebabify - rename files and directories to kebab-case.
#
#   My_File Name (1).TXT  ->  my-file-name-1.txt
#   HTTPServerConfig/     ->  http-server-config/
#
# Flow: always shows a full preview first, then asks for confirmation
# before touching anything.
#
# Works on bash 3.2+ (macOS) and bash 4/5. Needs only POSIX find/sed/tr/awk.

set -o pipefail

PROG=${0##*/}
RECURSIVE=0
DEPTH=""                 # empty = unlimited
KEEP_UNDERSCORE=0
PREVIEW_ONLY=0           # -n: show the preview, then stop
ASSUME_YES=0             # -y: skip the confirmation prompt (for scripts)
DEPTH_WARN_ABOVE=2       # extra warning when recursion goes deeper than this

DRY_RUN=1                # internal: 1 during the preview pass, 0 during the real pass
QUIET=0                  # internal: silence repeat warnings during the real pass
PLAN_FILE=""             # internal: temp file listing planned targets

RAW=()                   # arguments as given
TARGETS=()               # validated, glob-expanded arguments
FIND_DEPTH=()            # (-maxdepth N) or empty
RENAMED=0 UNCHANGED=0 SKIPPED=0

HAVE_ICONV=0
command -v iconv >/dev/null 2>&1 && HAVE_ICONV=1

# ---------------------------------------------------------------- helpers ---

usage() {
  cat <<EOF
Usage: $PROG [options] [--] PATH...

Rename files and directories to kebab-case: lowercase, words separated by '-',
and only [a-z0-9.-] left in the name, so no quoting is ever needed in a shell.
File extensions are kept (lowercased). Leading dots (hidden files) are kept.

Nothing is renamed until you have seen the full preview and confirmed it.

PATH can be files, directories, or globs. Unquoted globs are expanded by your
shell; quoted globs (e.g. '*.TXT') are expanded by this script.

Options:
  -r, --recursive    Also rename everything inside directory arguments.
  -d, --depth N      Limit recursion to N levels (1 = direct children only).
                     Implies --recursive.
  -u, --underscore   Keep underscores instead of converting them to '-'.
  -n, --dry-run      Show the preview and stop (no prompt, no changes).
  -y, --yes          Skip the confirmation prompt. The preview is still shown.
  -h, --help         Show this help.

Prompts: Enter accepts the default. Normally that is [Y/n]. If recursion goes
deeper than $DEPTH_WARN_ABOVE levels you get a depth warning and the default flips to [y/N].

Examples:
  $PROG My_Report.PDF
  $PROG *                          # preview, then confirm
  $PROG -r Photos Docs             # recurse without limit
  $PROG -rd 2 -u ~/Downloads       # two levels deep, keep underscores
  $PROG -rn .                      # preview only
  $PROG -r '*.TXT'                 # quoted glob, expanded by the script
EOF
}

die()         { printf '%s: %s\n' "$PROG" "$*" >&2; exit 1; }
warn()        { (( QUIET )) || printf '%s: warning: %s\n' "$PROG" "$*" >&2; }
warn_always() { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }

cleanup() { [[ -n $PLAN_FILE ]] && rm -f "$PLAN_FILE"; }

# ask PROMPT DEFAULT(y|n) -> 0 for yes, 1 for no
ask() {
  local reply hint='[Y/n]'
  [[ $2 == n ]] && hint='[y/N]'
  read -r -p "$1 $hint " reply
  case $reply in
    [yY]*) return 0 ;;
    [nN]*) return 1 ;;
    '')    [[ $2 == y ]] ;;
    *)     return 1 ;;
  esac
}

# ------------------------------------------------------------ name logic ---

# slugify STRING -> kebab-case slug (may be empty). Does not touch extensions.
slugify() {
  local s=$1 allowed='a-z0-9' t
  (( KEEP_UNDERSCORE )) && allowed='a-z0-9_'

  # Best-effort transliteration of accents (é -> e). Skipped if no iconv.
  if (( HAVE_ICONV )); then
    t=$(printf '%s' "$s" | iconv -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null)
    [[ $? -eq 0 && -n $t ]] && s=$t
  fi

  printf '%s' "$s" \
    | tr '\n' ' ' \
    | sed -E 's/([a-z0-9])([A-Z])/\1-\2/g; s/([A-Z]+)([A-Z][a-z])/\1-\2/g' \
    | tr '[:upper:]' '[:lower:]' \
    | sed -E "s/[^$allowed]+/-/g; s/-+/-/g; s/^-+//; s/-+\$//"
}

# kebab NAME IS_DIR -> new basename (prints nothing if the result is empty)
kebab() {
  local name=$1 is_dir=$2 lead="" stem ext="" e slug

  # Preserve leading dots (hidden files).
  while [[ $name == .* ]]; do lead+=.; name=${name#.}; done
  [[ -n $name ]] || { printf '%s' "$1"; return; }   # '.', '..' etc: leave alone

  stem=$name
  if (( ! is_dir )) && [[ $name == *.* ]]; then
    e=${name##*.}
    if [[ $e =~ ^[A-Za-z0-9]+$ ]]; then
      ext=.$e
      stem=${name%.*}
      # keep .tar.gz / .tar.xz style double extensions together
      if [[ $stem == *.[Tt][Aa][Rr] ]]; then
        ext=.${stem##*.}$ext
        stem=${stem%.*}
      fi
      ext=$(printf '%s' "$ext" | tr '[:upper:]' '[:lower:]')
    fi
  fi

  slug=$(slugify "$stem")
  [[ -n $slug ]] || return 0
  printf '%s' "$lead$slug$ext"
}

# rename_one PATH -> renames only the basename, never moves between dirs.
# In the preview pass (DRY_RUN=1) it only prints and records the plan.
rename_one() {
  local path=$1 dir base new target is_dir=0

  if [[ ! -e $path && ! -L $path ]]; then
    warn "no longer exists (renamed via an earlier argument?): $path"
    SKIPPED=$((SKIPPED + 1))
    return
  fi

  [[ -d $path && ! -L $path ]] && is_dir=1
  base=${path##*/}
  if [[ $path == */* ]]; then dir=${path%/*}; [[ -n $dir ]] || dir=/; else dir=.; fi

  new=$(kebab "$base" "$is_dir")
  if [[ -z $new ]]; then
    warn "name would be empty, skipping: $path"
    SKIPPED=$((SKIPPED + 1))
    return
  fi
  if [[ $new == "$base" ]]; then
    UNCHANGED=$((UNCHANGED + 1))
    return
  fi

  target=$dir/$new
  # Refuse to clobber. (-ef allows case-only renames on case-insensitive disks.)
  if [[ ( -e $target || -L $target ) && ! $path -ef $target ]]; then
    warn "target exists, skipping: $path -> $new"
    SKIPPED=$((SKIPPED + 1))
    return
  fi

  if (( DRY_RUN )); then
    printf '  %s -> %s\n' "$path" "$new"
    printf '%s\n' "$target" >> "$PLAN_FILE"
    RENAMED=$((RENAMED + 1))
  elif mv -- "$path" "$target"; then
    RENAMED=$((RENAMED + 1))
  else
    warn_always "mv failed: $path"
    SKIPPED=$((SKIPPED + 1))
  fi
}

# process_target PATH -> children first (deepest first), then PATH itself
process_target() {
  local t=$1 p
  local list=()

  if (( RECURSIVE )) && [[ -d $t && ! -L $t ]]; then
    # NUL-delimited so any filename is safe. -depth = children before parents,
    # so renaming a directory never invalidates paths still waiting in the list.
    # The whole list is collected BEFORE any rename happens.
    while IFS= read -r -d '' p; do
      list+=("$p")
    done < <(find "$t" -mindepth 1 "${FIND_DEPTH[@]}" -depth -print0)

    for p in "${list[@]}"; do
      rename_one "$p"
    done
  fi

  rename_one "$t"
}

run_pass() {
  local t
  RENAMED=0 UNCHANGED=0 SKIPPED=0
  for t in "${TARGETS[@]}"; do process_target "$t"; done
}

# ----------------------------------------------------- depth safety check ---

# scan_tree DIR -> "<max depth> <item count>" (respects --depth)
scan_tree() {
  find "$1" -mindepth 1 "${FIND_DEPTH[@]}" -print 2>/dev/null | awk -v base="$1" '
    BEGIN { b = gsub("/", "/", base) }
    { n = gsub("/", "/") - b; if (n > m) m = n }
    END { print m + 0, NR }'
}

# depth_warning -> prints a warning and returns 0 if recursion is deeper than
# DEPTH_WARN_ABOVE; returns 1 (silently) otherwise.
depth_warning() {
  (( RECURSIVE )) || return 1
  [[ -z $DEPTH || $DEPTH -gt $DEPTH_WARN_ABOVE ]] || return 1

  local t d c max=0 total=0
  for t in "${TARGETS[@]}"; do
    [[ -d $t && ! -L $t ]] || continue
    read -r d c <<<"$(scan_tree "$t")"
    (( d > max )) && max=$d
    total=$((total + c))
  done
  (( max > DEPTH_WARN_ABOVE )) || return 1

  printf 'WARNING: recursion reaches %d levels deep (%d items below the given directories).\n' "$max" "$total" >&2
  [[ -z $DEPTH ]] && printf '         No --depth limit set; use -d N to cap it.\n' >&2
  return 0
}

# ------------------------------------------------------------- arguments ---

add_target() {
  local a=$1 m found=0
  while [[ $a == */ && $a != / ]]; do a=${a%/}; done
  [[ $a == / ]] && die "refusing to operate on /"

  if [[ -e $a || -L $a ]]; then
    [[ $a == -* ]] && a=./$a
    TARGETS+=("$a")
  elif [[ $a == *[*?[]* ]]; then
    # Quoted/unmatched glob: expand it ourselves (no word splitting).
    local IFS=
    for m in $a; do
      if [[ -e $m || -L $m ]]; then
        [[ $m == -* ]] && m=./$m
        TARGETS+=("$m")
        found=1
      fi
    done
    (( found )) || warn "no match: $a"
  else
    warn "not found: $a"
  fi
}

parse_args() {
  local flags expanded i c rest
  while (( $# )); do
    case $1 in
      -r|--recursive)  RECURSIVE=1; shift ;;
      -u|--underscore) KEEP_UNDERSCORE=1; shift ;;
      -n|--dry-run)    PREVIEW_ONLY=1; shift ;;
      -y|--yes)        ASSUME_YES=1; shift ;;
      -h|--help)       usage; exit 0 ;;
      -d|--depth)
        [[ -n $2 ]] || die "$1 needs a number"
        DEPTH=$2; RECURSIVE=1; shift 2 ;;
      --depth=*)       DEPTH=${1#--depth=}; RECURSIVE=1; shift ;;
      --)              shift; RAW+=("$@"); break ;;
      --*)             usage >&2; die "unknown option: $1" ;;
      -[!-]?*)
        # bundled short flags: -rn, -rd2, -ru ...
        flags=${1#-}; shift; expanded=()
        for (( i = 0; i < ${#flags}; i++ )); do
          c=${flags:i:1}
          if [[ $c == d ]]; then
            rest=${flags:i+1}
            expanded+=(-d)
            [[ -n $rest ]] && expanded+=("$rest")
            break
          fi
          expanded+=("-$c")
        done
        set -- "${expanded[@]}" "$@" ;;
      -*)              usage >&2; die "unknown option: $1" ;;
      *)               RAW+=("$1"); shift ;;
    esac
  done

  if [[ -n $DEPTH && ! $DEPTH =~ ^[1-9][0-9]*$ ]]; then
    die "--depth must be a positive integer (got '$DEPTH')"
  fi
}

# ------------------------------------------------------------------ main ---

main() {
  local a n deep=0 dups

  parse_args "$@"
  (( ${#RAW[@]} )) || { usage >&2; exit 1; }

  for a in "${RAW[@]}"; do add_target "$a"; done
  (( ${#TARGETS[@]} )) || die "nothing to rename"

  [[ -n $DEPTH ]] && FIND_DEPTH=(-maxdepth "$DEPTH")

  PLAN_FILE=$(mktemp "${TMPDIR:-/tmp}/kebabify.XXXXXX") || die "cannot create temp file"
  trap cleanup EXIT

  # ---- Pass 1: preview (changes nothing) ----------------------------------
  echo "Planned renames:"
  DRY_RUN=1 QUIET=0
  run_pass
  n=$RENAMED

  if (( n == 0 )); then
    printf '\nNothing to rename (%d already fine, %d skipped).\n' "$UNCHANGED" "$SKIPPED"
    exit 0
  fi

  # Two different items that would end up with the same name?
  dups=$(sort "$PLAN_FILE" | uniq -d)
  if [[ -n $dups ]]; then
    warn_always "these names would be produced more than once; only one item per name can be renamed:"
    printf '  %s\n' "$dups" >&2
  fi

  printf '\n%d to rename, %d already fine, %d skipped.\n' "$n" "$UNCHANGED" "$SKIPPED"

  if (( PREVIEW_ONLY )); then
    echo "(preview only, nothing was changed)"
    exit 0
  fi

  # ---- Confirmation -------------------------------------------------------
  depth_warning && deep=1

  if (( ! ASSUME_YES )); then
    [[ -t 0 ]] || die "no terminal to confirm on. Re-run interactively, or pass --yes to skip the prompt."
    if (( deep )); then
      ask "Rename $n items despite the depth warning?" n || { echo "Aborted. Nothing was renamed."; exit 130; }
    else
      ask "Rename $n items?" y || { echo "Aborted. Nothing was renamed."; exit 130; }
    fi
  fi

  # ---- Pass 2: do it -------------------------------------------------------
  DRY_RUN=0 QUIET=1
  run_pass
  printf 'Done: %d renamed, %d skipped.\n' "$RENAMED" "$SKIPPED"
}

main "$@"
