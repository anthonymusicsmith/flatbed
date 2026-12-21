# Backlog

Top is next.

1. iPhone: check crop drag, loop, markers, tray paste and Save to Photos on Appetize.
2. Mac: music should move with edits like markers do (currently stays at its timeline position).
3. Mac: per-track music volume (music and clip sound currently mix at the same level).

## Done

- iPhone black/frozen preview: cause was AVFoundation's -19230 'image queue does not support this pixel format'; fixed with a BGRA Core Image compositor. Verified playing in CI simulator (7s -> 10s, layer ready).
- Removed the heavy playback diagnostics; kept the small -demo report.
