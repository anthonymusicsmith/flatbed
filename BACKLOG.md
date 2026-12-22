# Backlog

Top is next.

1. iPhone: check crop drag, loop, markers, tray paste and Save to Photos on Appetize.

## Done

- Android prototype: add, mark, cut/copy/paste, undo/redo, play across joins, save to gallery. Passes on GitHub's virtual phone. Watch: one 1.3 s hold-up during playback there; needs checking on a real phone.

- Music follows edits (Mac + iPhone); Music Louder / Quieter.

- iPhone black/frozen preview: cause was AVFoundation's -19230 'image queue does not support this pixel format'; fixed with a BGRA Core Image compositor. Verified playing in CI simulator (7s -> 10s, layer ready).
- Removed the heavy playback diagnostics; kept the small -demo report.

## Android (after the iPad keyboard/trackpad check)
2. Filmstrip strip: yellow In/Out box, snapping, pinch to zoom.
3. Per-clip crop, markers, loop, undo/redo.
4. Music, clip sound off, volume matching.
5. Hardware keyboard and trackpad.
