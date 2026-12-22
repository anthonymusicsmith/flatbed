# Backlog

Top is next.

1. iPhone: check crop drag, loop, markers, tray paste and Save to Photos on Appetize.

## Done

- Music follows edits (Mac + iPhone); Music Louder / Quieter.

- iPhone black/frozen preview: cause was AVFoundation's -19230 'image queue does not support this pixel format'; fixed with a BGRA Core Image compositor. Verified playing in CI simulator (7s -> 10s, layer ready).
- Removed the heavy playback diagnostics; kept the small -demo report.

## Android (after the iPad keyboard/trackpad check)
1. Prototype: Kotlin app on Media3. Open two videos, scrub, mark In/Out, copy, paste at the playhead, play the result, save to the gallery. Build an APK in GitHub Actions.
2. Filmstrip strip: yellow In/Out box, snapping, pinch to zoom.
3. Per-clip crop, markers, loop, undo/redo.
4. Music, clip sound off, volume matching.
5. Hardware keyboard and trackpad.
