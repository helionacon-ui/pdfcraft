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
    bounds="$(adb shell cat /sdcard/ui.xml | tr '>' '>\n' | grep "text=\"$1\"" | grep -o 'bounds="[^"]*"' | head -1 | grep -o '[0-9]\+' | tr '\n' ' ')"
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
nodes; tap_text "Allow" || tap_text "Allow all" || true; sleep 3; wait_dialogs; shot after-permission

echo "== ask the app to open its picker"
adb shell am start -n "$activity" --ez craft.test.pick true; sleep 3
adb shell input tap 3 3; sleep 8; wait_dialogs; front; shot picker
nodes
echo "== choose prueba.jpg"
tap_text "prueba.jpg" || true; sleep 2; nodes | head -20
tap_text "SELECT" || tap_text "Select" || tap_text "OPEN" || tap_text "Open" || true
sleep 10; front; shot after-pick

echo "== log"
adb logcat -d -v brief | grep -E "$tag|TEST|AndroidRuntime|FATAL|DEBUG   |libc    |craft\.android|RustStdoutStderr" | tail -150
