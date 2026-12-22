#!/bin/bash
# Runs inside the emulator step: install, run the edit test, collect the report.
set -e
adb shell settings put global hide_error_dialogs 1
cd Android/app/build/outputs/apk
adb install -r debug/app-debug.apk
adb install -r androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w org.flatbed.flatbed.test/androidx.test.runner.AndroidJUnitRunner | tee /tmp/instrument.log
echo "--- report ---"
adb exec-out run-as org.flatbed.flatbed cat files/report.txt || true
adb exec-out run-as org.flatbed.flatbed cat files/android.png > /tmp/android.png || true
if ! grep -q "^OK (" /tmp/instrument.log; then
  adb logcat -d -t 400 | grep -E "Exo|Transformer|MediaCodec|AndroidRuntime|TestRunner" | tail -80
  exit 1
fi
