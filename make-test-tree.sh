#!/usr/bin/env bash
#
# make-test-tree.sh - build a nasty, 5-levels-deep test tree for kebabify.sh
#
# Usage: make-test-tree.sh TEST_DIR
#
# Refuses to touch TEST_DIR if it already exists, so it can't clobber real data.
# All files are empty; only the names matter.

set -u

PROG=${0##*/}

[[ ${1:-} && ${1:-} != -h && ${1:-} != --help ]] || {
  echo "Usage: $PROG TEST_DIR" >&2
  exit 1
}

ROOT=$1
[[ -e $ROOT || -L $ROOT ]] && { echo "$PROG: '$ROOT' already exists, refusing to overwrite." >&2; exit 1; }

# Folder names, one per level (5 levels deep, each one awkward in a different way)
L1="Level_One"
L2="Second Level (Copy)"
L3="thirdLevelCamelCase"
L4="FOURTH-LEVEL.v2"
L5="Fifth & Final [DIR]"

D1="$ROOT/$L1"
D2="$D1/$L2"
D3="$D2/$L3"
D4="$D3/$L4"
D5="$D4/$L5"

mkdir -p -- "$D5" || exit 1

COUNT=0
mk() { # mk DIR NAME...
  local dir=$1 name; shift
  for name in "$@"; do
    : > "$dir/$name" && COUNT=$((COUNT + 1))
  done
}

# --- level 0: the root itself ------------------------------------------------
mk "$ROOT" \
  "Simple_File.TXT" \
  "already-clean.txt" \
  "README" \
  "Makefile" \
  "-leading-dash.txt" \
  ".Hidden_Config.JSON" \
  ".gitignore"

# --- level 1: spaces, case, underscores ---------------------------------------
mk "$D1" \
  "My Holiday Photos.JPG" \
  "UPPER_CASE_NAME.PNG" \
  "snake_case_file.py" \
  "Mixed_Case And Spaces.md" \
  "  leading and trailing spaces  .txt" \
  "double  space   name.txt" \
  "tab"$'\t'"separated.txt"

# --- level 2: punctuation / shell-hostile characters --------------------------
mk "$D2" \
  "Report (final) (1).pdf" \
  "Tom & Jerry's \"Best\" Hits.mp3" \
  'cost $5 #1 100%.txt' \
  "wild*card?.txt" \
  "a;b|c<d>e.txt" \
  "back\\slash.txt" \
  'tilde~backtick`bang!.txt' \
  "[brackets] {braces} (parens).log" \
  "semi;colon&amp.sh"

# --- level 3: camelCase, acronyms, versions -----------------------------------
mk "$D3" \
  "camelCaseFileName.js" \
  "PascalCaseFileName.ts" \
  "HTTPServerConfig.yaml" \
  "parseXMLToJSON.py" \
  "myFile2Final.txt" \
  "v1.2.3-Release_Notes.TXT" \
  "file.name.with.many.dots.TXT" \
  "IMG_0001.JPG"

# --- level 4: extensions and edge cases ---------------------------------------
mk "$D4" \
  "Backup.TAR.GZ" \
  "archive.tar.xz" \
  "weird.ExT" \
  "noextension" \
  "trailing-dot." \
  "Not An Extension. Really" \
  ".hidden.TAR.GZ" \
  ".env.Local"

# --- level 5: unicode, empties, collisions ------------------------------------
mk "$D5" \
  "Café Münchën.txt" \
  "naïve résumé.docx" \
  "日本語ファイル.txt" \
  "Ünïcödé_Mix_日本.md" \
  "!!!.txt" \
  "___.txt" \
  "---.txt" \
  "Foo_Bar.txt" \
  "foo-bar.TXT" \
  "Foo Bar.txt" \
  "FOO BAR.txt" \
  "new"$'\n'"line.txt"

DIRS=$(find "$ROOT" -mindepth 1 -type d | wc -l | tr -d ' ')

cat <<EOF
Created: $ROOT
  $COUNT files, $DIRS directories, 5 levels deep

Try:
  kebabify.sh -n  -r "$ROOT"            # preview only
  kebabify.sh -rd 2 "$ROOT"             # shallow, no depth warning
  kebabify.sh -r  "$ROOT"               # deep: depth warning, default N
  kebabify.sh -ru "$ROOT"               # keep underscores
  find "$ROOT" | sort                   # inspect the result

Expected oddities:
  - '!!!.txt', '___.txt', '---.txt' end up with an empty name -> skipped
  - the Foo_Bar / foo-bar / Foo Bar / FOO BAR group collides -> only one wins
  - accents/CJK depend on your locale + iconv (CJK usually -> skipped)
EOF
