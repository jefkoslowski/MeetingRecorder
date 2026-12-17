#!/bin/sh
# Packs the folder $1 (Meeting Recorder.app and the Applications link) into the compressed DMG $2 with a background picture and
# a fixed 660 x 400 window (the bounds add the 28-point title bar): Meeting Recorder on the left, Applications on the right, the arrow between them.
# Finder keeps that layout in the volume's .DS_Store and only an AppleScript to Finder writes it, so this needs a
# logged-in desktop session, and the first run may ask to let the terminal control Finder.
set -eu
[ $# -eq 2 ] || { echo "usage: scripts/dmg-layout.sh <folder> <out.dmg>" >&2; exit 2; }
# Made absolute before the cd below, so a relative path is the caller's.
abspath() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
SRC=$(abspath "$1")
OUT=$(abspath "$2")
cd "$(dirname "$0")/.."
# Finder addresses a disk by its name, so the layout runs on a volume with a name of its own (this process's id), never
# the name of a volume already mounted (an unrelated disk image or the system's can carry "Meeting Recorder").
# The finished volume is renamed to "Meeting Recorder" before it is converted, so the shipped image keeps its name.
LAYOUT="Meeting Recorder layout $$"
[ ! -e "/Volumes/$LAYOUT" ] || { echo "error: /Volumes/$LAYOUT is already mounted; run again" >&2; exit 1; }
WORK=$(mktemp -d)
MOUNT=
cleanup() {
  [ -z "$MOUNT" ] || hdiutil detach -quiet -force "$MOUNT" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT
mkdir "$WORK/bg"
swift scripts/dmg-background.swift "$WORK/bg/background.tiff"
SIZE_MB=$(( $(du -sm "$SRC" | cut -f1) + 20 ))
hdiutil create -quiet -volname "$LAYOUT" -srcfolder "$SRC" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$WORK/rw.dmg"
# A fixed mount point keeps a copy of Meeting Recorder that is already mounted from being picked up instead.
MOUNT=$WORK/mnt
mkdir "$MOUNT"
hdiutil attach -quiet -readwrite -noverify -noautoopen -nobrowse -mountpoint "$MOUNT" "$WORK/rw.dmg" >/dev/null
mkdir "$MOUNT/.background"
cp "$WORK/bg/background.tiff" "$MOUNT/.background/background.tiff"
chflags hidden "$MOUNT/.background"
# -nobrowse hides the volume from Finder's AppleScript, so the layout is written through a second, browsable mount.
hdiutil detach -quiet "$MOUNT"
MOUNT=
VOLUME=$(hdiutil attach -noverify -noautoopen -readwrite "$WORK/rw.dmg" | sed -n 's#.*\(/Volumes/.*\)$#\1#p' | head -n 1)
[ -n "$VOLUME" ] || { echo "could not mount the disk image for layout" >&2; exit 1; }
MOUNT=$VOLUME
# Finder learns of the volume a moment after hdiutil returns. Asked before then, it answers "Can't get disk" (-1728).
finder_has_disk() { [ "$(osascript -e "tell application \"Finder\" to exists disk \"$LAYOUT\"" 2>/dev/null)" = true ]; }
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do finder_has_disk && break; sleep 0.5; done
finder_has_disk || { echo "Finder did not see the mounted disk image" >&2; exit 1; }
osascript <<S
tell application "Finder"
  tell disk "$LAYOUT"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "Meeting Recorder.app" of container window to {170, 190}
    set position of item "Applications" of container window to {490, 190}
    delay 1
    set the bounds of container window to {200, 120, 860, 548}
    update without registering applications
    delay 2
    close
  end tell
end tell
S
# Finder writes .DS_Store a moment after the window closes.
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$MOUNT/.DS_Store" ] && break; sleep 1; done
[ -f "$MOUNT/.DS_Store" ] || { echo "Finder did not write the window layout" >&2; exit 1; }
sync
# The rename moves the mount point, so the volume is detached by its device node, which the rename does not change.
DEV=$(diskutil info "$MOUNT" | sed -n 's/^ *Device Node: *//p')
[ -n "$DEV" ] || { echo "could not read the device of the layout volume" >&2; exit 1; }
diskutil rename "$MOUNT" "Meeting Recorder" >/dev/null
MOUNT=$DEV
hdiutil detach -quiet "$MOUNT"
MOUNT=
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -o "$OUT"
