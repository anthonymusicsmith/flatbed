# Decisions

One line each, newest at the bottom.

- 2026-12-19 Mac app is native Swift/AppKit, no Xcode project: `build.sh` + swiftc keeps it tiny and buildable from the command line.
- 2026-12-19 Edits are a list of source-file segments; nothing re-encodes until save. Makes cut/copy/paste instant.
- 2026-12-19 Universal Mac build (arm64 + x86_64), macOS 12+, because the main user's Mac is Intel.
- 2026-12-20 Clips fill the first clip's frame by default; F flips to fit. Avoids a "choose aspect" dialog.
- 2026-12-20 Markers saved as a hidden xattr on the video file, so the video itself isn't rewritten for marker-only saves.
- 2026-12-20 Volume matching references the first clip, capped at +/-18 dB, with a soft limiter (MTAudioProcessingTap).
- 2026-12-20 Removed "Save Smaller Copy"; File > Open With hands off to Permute/Compressor instead (avoid bloat).
- 2026-12-21 Repo made public by the owner; GitHub Actions minutes are free for public repos.
- 2026-12-21 CI moved to macos-15-intel: Apple-silicon runner queues were timing out for capacity.
- 2026-12-21 CI selects the newest non-beta Xcode on the runner: the Intel image's default Xcode has an older MediaToolbox signature.
- 2026-12-21 Work happens on `dev`; merging to `main` (which publishes the Mac app download and the IPA) waits for the owner's OK.
- 2026-12-21 Appetize test uploads allowed from `dev` too: it's a private test link, not production.
- 2026-12-21 Test videos live in Tests/Fixtures (made once with ffmpeg); CI no longer installs ffmpeg, which hung on Intel runners. Steps have time limits.
- 2026-12-21 Video layout output pinned to Rec. 709 SDR: iPhone's screen layer rejected the default pixel format (error -19230). HDR clips get shown/saved as SDR.
- 2026-12-21 iPhone uses a small Core Image compositor that outputs BGRA frames; Rec. 709 tagging alone didn't stop the -19230 pixel-format failure. Mac keeps Apple's built-in renderer.
- 2026-12-21 Owner approved merging dev to main (iPhone playback fix, Intel CI).
- 2026-12-21 Music follows edits; music spanning a cut keeps playing continuously (no jump in the song); music starting inside a removed section loses that part.
- 2026-12-21 Music level is 0-100% in 10% steps via Music Louder/Quieter (AVAudioMix volume can't exceed 100%).
- 2026-12-21 Owner approved merging music changes to main.
- 2026-12-21 With a selection, Play starts at the In point unless the playhead is already inside the range (owner request); playback doesn't stop at Out unless Loop is on.
- 2026-12-21 Double-tap/double-click a clip on the strip selects the whole clip (owner request); iPhone More menu gains Select This Clip and Select All.
- 2026-12-21 Owner approved merging play-from-In and clip selection to main and updating the phone.
- iPhone strip pinch-to-zoom (up to 60×): when zoomed the playhead stays centred and sliding moves the timeline under it (iMovie-style) — easiest way to land on an exact frame with a thumb. Yellow handles freeze the view while dragged. Frames capped at 150 so deep zoom doesn't stall loading.
- iPad keyboard: same keys as the Mac via SwiftUI `.commands` (also gives the iPadOS menu bar and ⌘-hold list). ⌘V pastes the newest tray clip (the iPad's clipboard equivalent). ⌘O opens the Photos picker; ⌘S saves to Photos. Left out: Set In/Out Times (⌥⌘I) and Extract to New Window (⌘E) — the iPad app has no such screens yet.
- iPad trackpad: ⌥-drag on the strip draws a new In/Out box (⌥ read via GameController's GCKeyboard, since SwiftUI drags carry no modifier keys). (Mac-style pointer shapes aren't available on iPad; the system round pointer is used.)
- Focus is mobile: iPhone/iPad and Android (user's call, 22 Dec 2026). Windows is parked. Android starts with a small copy/paste/save prototype, because smooth preview of edited clips is the main technical risk.
- Android prototype: Kotlin + Compose + Media3, min Android 10 (saves to the gallery with no permission prompt). Preview is an ExoPlayer playlist of clipped files; saving uses Transformer. Same one-timeline-plus-tray design as the iPhone.
- Android is tested on a virtual phone in GitHub Actions, since there's no real device. It proves edits, playback and saving work, but not real-phone smoothness.
- Android-only and docs-only pushes no longer rebuild the Mac and iPhone apps.
- Aligned with Apple's Human Interface Guidelines (read 25 Dec 2026): 
  - iPhone/iPad: no app name as screen title; Save stands apart as the one prominent button; plain (untinted) editing icons; 44 pt targets; no text under 11 pt; no yellow text on white; alerts have a short title plus details, and the Photos one opens Settings; the empty screen has an Add Videos button; zoom also has buttons and ⌘+/⌘−; VoiceOver can read and move the timeline.
  - Sound plays with the phone on silent (audio category "playback"), because people start playback on purpose.
  - Both menu bars use the same order: File, Edit, View, Mark, Clip, Playback, Window, Help. Every keyboard shortcut is unchanged.
  - Mac: single-key shortcuts show at the right of the menu instead of in brackets. They're set only while a menu is open, so they can't steal typing in text boxes.
  - Left alone on purpose: ⌘E and ⌘T keep Flatbed's meaning (Apple allows this when the standard action doesn't apply); no Mac toolbar, to keep the window lightweight; Save As stays rather than Duplicate.
- CI moved back to Apple-silicon Macs (macos-26): no Intel machines were available on 25 Dec, and these are faster. The Mac app is still built for both Intel and Apple silicon.
