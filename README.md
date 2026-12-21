# Flatbed

A tiny, free, open source video editor for the Mac, in the spirit of the
much-missed Shave Video. No projects, no libraries, no export dialog.
Open a video, cut, copy, paste, save.

Named after the flatbed editing tables film editors used to cut on by hand.

## How it works

- **Open** any video macOS can play (MOV, MP4, M4V and more). Each file gets its own window.
- The strip under the video is a **filmstrip** of frames, with a line wherever two clips join.
- Press **I** and **O** to mark in and out at the playhead. The range shows as a **yellow box**. Drag its edges to adjust, like Final Cut. Clicking the strip moves the playhead without losing your range. **⌥-drag** draws a new range. **Double-click a clip** on the strip to select the whole clip; ⌘A selects everything. Delete it and you're back to an empty window.
- **⌘X / ⌘C** cut or copy the selection. **⌫** deletes it.
- **⌘V** pastes at the playhead (never over your selection), then leaves the playhead at the end of what you pasted. Press ⌘V again and the next clip goes straight after. That's how you build a compilation.
- Paste works **between windows**. You can also copy video files in Finder and paste them in, or drag files onto a window.
- **⌘N** gives you an empty window to paste a compilation into.
- **⌘S** saves straight back to the file, like a text editor. **⇧⌘S** (Save As) lets you choose a new name and format (MOV, MP4 or M4V).
- **⌘Z** undoes anything. **⌘T** trims to the selection.
- **⌘L** turns on loop playback: it repeats the yellow range, or the whole video if nothing is selected. You can drag the yellow edges while it loops.
- The first video sets the frame size. Clips you add after are **cropped to fill** it automatically, no questions asked. Press **F** on a clip to switch it to fit with black bars instead (and F again to go back). With a yellow range, F does every clip the range touches.
- **Drag the picture** of a cropped clip to choose which part stays in frame (the cursor turns into a hand). Double-click the picture to re-centre it.
- **M** drops a numbered marker at the playhead (M on a marker removes it). Dragging the playhead or the yellow edges snaps to markers and clip joins. **↑ / ↓** jump to the previous / next marker or join.
- As soon as there's a marker, a **marker list** slides in on the left. Click one to jump there; right-click to remove it. The current marker stays highlighted as you play.
- Markers are **saved with the file** (as a hidden attribute, so the video itself isn't touched). If only markers changed, ⌘S saves instantly with no re-encode.
- **J / K / L** shuttle like Final Cut: L plays forward (press again for 2×, 4×, 8×), J plays backwards the same way, K stops.
- **⌘↑ / ⌘↓** change volume, **⌥⌘↓** mutes.
- **⌘E** opens the yellow range (or the whole video) in a **new window**, ready to save as its own file.
- **⇧⌘C** copies the current frame as a picture; **⌥⌘S** saves it as a PNG next to the video, no dialog.
- **Volumes match automatically.** Each clip is measured once and turned up or down to match the first clip, with a soft limiter so boosted clips don't distort. **Clip → Match Volume** switches it off for a clip that should keep its own level.
- **Clip → Clip Sound Off** silences the clip under the playhead (or every clip in the yellow range). Do it again to bring the sound back.
- **Drop a music or voiceover file** onto the window (or paste one copied in Finder) and it plays under the video from the playhead. It shows as a green bar on the strip, gets mixed in when you save, and **Clip → Remove Music** takes it off.
- Music moves with your edits like markers do: paste before it and it shifts later, cut before it and it shifts earlier. Music that spans a cut plays straight through it. **Clip → Music Louder / Music Quieter** set its level in 10% steps.
- **File → Save Audio Only** saves the soundtrack as an M4A next to the video, no dialog.
- **File → Open With** hands the video to any app that can open it, like Permute or Compressor for heavy converting. Unsaved changes are saved first.
- **⌥⌘I**, or a click on the status bar, lets you type exact In and Out times (1:23.4, 83.4 or 1:02:03.5).
- **Space** plays and pauses. With a yellow range, play starts from its In point (unless the playhead is already inside the range). **← →** step a frame. **⇧← ⇧→** jump a second. **Esc** clears the selection.

Clips with different sizes or orientations (say, an iPhone video pasted into a screen recording) are scaled to fit the first clip's frame.

## Building

You need Apple's free command line tools (`xcode-select --install`), then:

```
./build.sh
open build/Flatbed.app
```

That builds one universal app that runs on both Apple Silicon and Intel Macs, macOS 12 or later.

## Notes

- Saving re-encodes at the highest quality, so long videos take a little while. The progress bar is bottom right.
- Saving over a file replaces it, just like ⌘S in a text editor. Use Save As to keep the original.

## License

MIT. See `LICENSE`.
