#!/usr/bin/env bash
#
# Download all comment reply media (images + videos/GIFs) from a
# Facebook Comment Exporter JSON export.
#
# Collects every URL from `images` and `videos` arrays. These only contain
# comment content media — profile images live in `profileImage` and are
# never included, so there is nothing extra to filter here.
#
# Usage:
#   ./download-images.sh [options] <export.json>
#
# Options:
#   -o DIR   Output directory (default: <json basename>_images)
#   -q       Quiet (only print errors)
#   -h       Show this help
#
# Filenames are <commentId>_<n>.<ext> so each image can be traced back to
# its comment in the JSON.

set -euo pipefail

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
}

QUIET=0
OUT_DIR=""
JSON_FILE=""

while getopts ":o:qh" opt; do
    case "$opt" in
        o) OUT_DIR="$OPTARG" ;;
        q) QUIET=1 ;;
        h) usage ;;
        *) echo "Unknown option: -$OPTARG" >&2; usage ;;
    esac
done
shift $((OPTIND - 1))

if [ $# -ne 1 ]; then
    echo "Error: exactly one JSON file argument required." >&2
    usage
fi

JSON_FILE="$1"

if [ ! -f "$JSON_FILE" ]; then
    echo "Error: file not found: $JSON_FILE" >&2
    exit 1
fi

log() { [ "$QUIET" -eq 1 ] || echo "$@"; }

BASE="$(basename "$JSON_FILE" .json)"
[ -z "$OUT_DIR" ] && OUT_DIR="${BASE}_images"
mkdir -p "$OUT_DIR"

# Flatten the hierarchical tree and emit one line per media file:
#   <commentId>\t<url>
# Comment nodes are identified by having a `commentId` and any media.
# NOTE: media URLs are time-limited (signed fbcdn URLs); download soon
# after scraping. `photoPageUrl` / `videoPageUrl` in the JSON are the
# permanent fallback links.
mapfile -t ENTRIES < <(
    jq -r '
        [ .. | objects | select(has("commentId")) ]
        | .[]
        | (.commentId // "unknown") as $id
        | (((.images // []) + (.videos // []))[])
        | select(. != null and . != "")
        | "\($id)\t\(.)"
    ' "$JSON_FILE" | sort -u
)

if [ ${#ENTRIES[@]} -eq 0 ]; then
    log "No media found in $JSON_FILE"
    exit 0
fi

log "Found ${#ENTRIES[@]} unique media file(s). Downloading to $OUT_DIR/"

total=0
ok=0
fail=0

for entry in "${ENTRIES[@]}"; do
    id="${entry%%$'\t'*}"
    url="${entry#*$'\t'}"

    # Per-comment counter for multi-image comments
    count_file="${OUT_DIR}/.count_${id}"
    n="$(cat "$count_file" 2>/dev/null || echo 0)"
    n=$((n + 1))
    echo "$n" > "$count_file"

    # Derive extension from the URL path (before the query string)
    path="${url%%\?*}"
    ext="${path##*.}"
    case "$ext" in
        jpg|jpeg|png|gif|webp|mp4|webm) ;;
        *) ext="jpg" ;;
    esac

    out="${OUT_DIR}/${id}_${n}.${ext}"

    if curl -sS -L --fail --retry 2 -o "$out" "$url" 2>/dev/null; then
        ok=$((ok + 1))
        log "  [${ok}/${#ENTRIES[@]}] ${id}_${n}.${ext}"
    else
        fail=$((fail + 1))
        rm -f "$out"
        log "  FAILED: comment ${id} image ${n}: ${url}"
    fi
    total=$((total + 1))
done

# Clean up the per-comment counter temp files
rm -f "${OUT_DIR}/.count_"*

log ""
log "Done: ${ok} downloaded, ${fail} failed, ${total} total. Files in: $OUT_DIR"

# Hint about expired URLs if there were failures
if [ "$fail" -gt 0 ]; then
    log "Tip: fbcdn media URLs expire. For failed ones, use the permanent"
    log "     'photoPageUrl' / 'videoPageUrl' links in the JSON (open in a"
    log "     browser while logged in)."
fi
