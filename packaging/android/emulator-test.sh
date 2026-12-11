#!/usr/bin/env bash
# Runs the Android build in an emulator and shows what happens: the app starts, its file picker
# is asked to open (the same call the app's Open makes), a file is chosen, and the log says
# whether the app could read it. Screenshots are printed as base64 PNGs between SHOT lines.
# usage: emulator-test.sh <apk> <application id> <log tag>
set -uo pipefail
apk="$1"; pkg="$2"; tag="$3"
activity="$pkg/com.craft.android.CraftActivity"

shot() {
    adb exec-out screencap -p > /tmp/shot.png
    convert /tmp/shot.png -resize 400x -colors 48 /tmp/shot-small.png
    echo "SHOT-BEGIN $1"; base64 -w0 /tmp/shot-small.png; echo; echo "SHOT-END $1"
}
front() { adb shell dumpsys activity activities | grep -E "topResumedActivity|mResumedActivity|ResumedActivity" | head -3; }
nodes() { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb shell cat /sdcard/ui.xml | tr '>' '>\n' | grep -o 'text="[^"]\+"[^>]*bounds="[^"]*"' | sed -E 's/text="([^"]*)".*bounds="([^"]*)"/\2 \1/' | head -60; }
tap_text() {
    local bounds
    bounds="$(adb shell cat /sdcard/ui.xml | tr '>' '>\n' | grep "text=\"$1\"" | grep -o 'bounds="[^"]*"' | grep -v '\[0,0\]\[0,0\]' | tail -1 | grep -o '[0-9]\+' | tr '\n' ' ')"
    echo "tap $1 at $bounds"
    [[ -z "$bounds" ]] && { echo "no node with text $1"; return 1; }
    read -r x1 y1 x2 y2 <<< "$bounds"
    adb shell input tap $(( (x1 + x2) / 2 )) $(( (y1 + y2) / 2 ))
}

convert -size 320x240 gradient:blue-orange /tmp/prueba.jpg
adb push /tmp/prueba.jpg /sdcard/Download/prueba.jpg
printf '%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj 3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%%%EOF\n' > /tmp/prueba.pdf
adb push /tmp/prueba.pdf /sdcard/Download/prueba.pdf
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/prueba.jpg >/dev/null

adb install -r "$apk"
adb logcat -c
# The emulator on a CI runner is slow: system apps that "aren't responding" are told to wait.
wait_dialogs() { for _ in 1 2 3; do adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; tap_text "Wait" >/dev/null || break; sleep 2; done; }
sleep 20; wait_dialogs
echo "== start"; adb shell am start -n "$activity"; sleep 30; wait_dialogs; front; shot start
# A permission dialog in front? Allow it.
for _ in 1 2 3; do nodes | head -5; tap_text "Allow" || tap_text "Allow all" || break; sleep 3; done; wait_dialogs; shot after-permission

# UI_TAPS="x,y x,y …": taps in the app itself, a screenshot after each, to reach the picker the
# way a person does. When given, the app is not asked to open its picker by the test request.
# (packaging/android/emulator-taps.txt holds them for a run started by a push.)
[[ -z "${UI_TAPS:-}" && -f "$(dirname "$0")/emulator-taps.txt" ]] && UI_TAPS="$(cat "$(dirname "$0")/emulator-taps.txt")"
if [[ -n "${UI_TAPS:-}" ]]; then
    n=0
    for tap in $UI_TAPS; do n=$((n + 1)); adb shell input tap "${tap%,*}" "${tap#*,}"; sleep 4; wait_dialogs; front; shot "tap-$n"; done
else
echo "== ask the app to open its picker"
adb shell am start -n "$activity" --ez craft.test.pick true; sleep 3
adb shell input tap 3 3; sleep 8; wait_dialogs; front; shot picker
fi
nodes
# The picker (a 1080-wide screen): the first file row, the drawer button, Downloads in the drawer.
in_picker() { front | grep -q documentsui; }
echo "== choose the test file (first row of Recent, else of Downloads)"
wait_dialogs; nodes | head -12
adb shell input tap 290 626; sleep 6; wait_dialogs
if in_picker; then
    adb shell input tap 73 192; sleep 3; wait_dialogs
    adb shell input tap 441 642; sleep 5; wait_dialogs; nodes | head -12; shot downloads
    adb shell input tap 290 626; sleep 6; wait_dialogs
fi
sleep 8; front; shot after-pick

echo "== log"
adb logcat -d -v brief | grep -E "$tag|TEST|AndroidRuntime|FATAL|DEBUG   |libc    |craft\.android|RustStdoutStderr" | tail -150
