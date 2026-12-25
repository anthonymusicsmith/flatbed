import AVFoundation
import GameController
import SwiftUI

// iPad keyboard and trackpad support: the same keys as the Mac app, shown
// in the iPad menu bar (and the ⌘-hold list) so they're easy to find.

extension Editor {
    /// ↑ / ↓: the previous or next marker or clip join.
    func jump(forward: Bool) {
        guard !isEmpty else { return }
        let points = Timeline.boundaries(segments) + markers
        let eps = CMTime(value: 1, timescale: 600)
        let t = playhead
        let target = forward ? points.filter { $0 > t + eps }.min()
                             : points.filter { $0 < t - eps }.max()
        guard let target else { return }
        pause()
        seek(target)
    }

    /// ← / →: one frame; with ⇧, one second.
    func step(back: Bool, big: Bool) {
        guard !isEmpty else { return }
        pause()
        if big {
            let d = CMTime(seconds: 1, preferredTimescale: 600)
            seek(back ? playhead - d : playhead + d)
        } else {
            player.currentItem?.step(byCount: back ? -1 : 1)
            playhead = player.currentTime()
        }
    }

    /// J / L: play backwards or forwards, faster with each press. K stops.
    func shuttle(forward: Bool) {
        guard !isEmpty else { return }
        let r = player.rate
        var next: Float
        if forward {
            next = r > 0 ? min(r * 2, 8) : 1
            if r <= 0, playhead >= total { seek(.zero) }
        } else {
            guard player.currentItem?.canPlayReverse == true else {
                step(back: true, big: true)
                return
            }
            next = r < 0 ? max(r * 2, -8) : -1
        }
        player.rate = next
        isPlaying = next != 0
    }

    func changeVolume(by delta: Float) {
        player.isMuted = false
        player.volume = max(0, min(1, player.volume + delta))
        flash("Volume \(Int((player.volume * 100).rounded()))%")
    }

    func toggleMute() {
        player.isMuted.toggle()
        flash(player.isMuted ? "Sound off" : "Sound on")
    }

    /// ⌘V: pastes the newest clip in the tray at the playhead.
    func pasteLatest() {
        guard let clip = tray.first else { return }
        paste(clip)
    }

    /// Is ⌥ held on a hardware keyboard? (⌥-drag on the strip draws a new
    /// In/Out box, as on the Mac.)
    static var optionHeld: Bool {
        guard let k = GCKeyboard.coalesced?.keyboardInput else { return false }
        return k.button(forKeyCode: .leftAlt)?.isPressed == true
            || k.button(forKeyCode: .rightAlt)?.isPressed == true
    }
}

/// The menu bar, laid out like the Mac's. Plain keys (Space, I, O, J/K/L,
/// arrows…) work as on the Mac.
struct EditorCommands: Commands {
    @ObservedObject var editor: Editor

    private func item(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }
    }

    private func check(_ title: String, _ on: Bool, _ toggle: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { _ in toggle() }))
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item("Add Videos…", "plus") { editor.showingPicker = true }
                .keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            item("Save to Photos", "square.and.arrow.down") { editor.saveToPhotos() }
                .keyboardShortcut("s")
                .disabled(editor.isEmpty || editor.saveProgress != nil)
            item("Save Frame to Photos", "photo") { editor.saveFrameToPhotos() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(editor.isEmpty)
        }
        CommandGroup(replacing: .undoRedo) {
            item("Undo", "arrow.uturn.backward") { editor.undo() }
                .keyboardShortcut("z")
                .disabled(!editor.canUndo)
            item("Redo", "arrow.uturn.forward") { editor.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!editor.canRedo)
        }
        CommandGroup(replacing: .pasteboard) {
            let sel = editor.selection != nil
            item("Cut", "scissors") { editor.cut() }.keyboardShortcut("x").disabled(!sel)
            item("Copy", "doc.on.doc") { editor.copy() }.keyboardShortcut("c").disabled(!sel)
            item("Paste", "doc.on.clipboard") { editor.pasteLatest() }
                .keyboardShortcut("v").disabled(editor.tray.isEmpty)
            item("Delete", "trash") { editor.delete() }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(!sel)
            item("Select All", "rectangle.on.rectangle") { editor.selectAll() }
                .keyboardShortcut("a").disabled(editor.isEmpty)
            Divider()
            item("Copy Frame", "photo.on.rectangle") { editor.copyFrame() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(editor.isEmpty)
            item("Trim to Selection", "timeline.selection") { editor.trim() }.keyboardShortcut("t").disabled(!sel)
        }
        CommandGroup(before: .toolbar) {
            item("Zoom In", "plus.magnifyingglass") { editor.zoom(by: 2) }
                .keyboardShortcut("+").disabled(editor.isEmpty || editor.zoom >= Editor.maxZoom)
            item("Zoom Out", "minus.magnifyingglass") { editor.zoom(by: 0.5) }
                .keyboardShortcut("-").disabled(editor.zoom <= 1)
        }
        CommandMenu("Mark") {
            Group {
                Button("Mark In") { editor.markIn() }.keyboardShortcut("i", modifiers: [])
                Button("Mark Out") { editor.markOut() }.keyboardShortcut("o", modifiers: [])
                Button("Select This Clip") { editor.selectClip(at: editor.playhead) }
                Button("Clear Selection") { editor.clearSelection() }
                    .keyboardShortcut(.escape, modifiers: []).disabled(editor.selection == nil)
                Divider()
                Button("Add / Remove Marker") { editor.toggleMarker() }.keyboardShortcut("m", modifiers: [])
                Button("Previous Marker or Join") { editor.jump(forward: false) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("Next Marker or Join") { editor.jump(forward: true) }
                    .keyboardShortcut(.downArrow, modifiers: [])
            }
            .disabled(editor.isEmpty)
        }
        CommandMenu("Clip") {
            let clip = editor.clipUnderPlayhead
            Group {
                check("Fill Frame", clip?.fill ?? false) { editor.toggleFill() }
                    .keyboardShortcut("f", modifiers: [])
                Button("Center Picture") { editor.recentreCrop() }.disabled(!editor.canRecenter)
                Divider()
                check("Match Volume", clip?.autoLevel ?? false) { editor.toggleAutoLevel() }
                check("Clip Sound Off", clip?.muted ?? false) { editor.toggleClipSound() }
            }
            .disabled(editor.isEmpty)
            Button("Music Louder") { editor.changeMusicVolume(0.1) }.disabled(!editor.canMusicLouder)
            Button("Music Quieter") { editor.changeMusicVolume(-0.1) }.disabled(editor.music.isEmpty)
            Button("Remove Music") { editor.removeMusic() }.disabled(editor.music.isEmpty)
        }
        CommandMenu("Playback") {
            Group {
                Button(editor.isPlaying ? "Pause" : "Play") { editor.togglePlay() }
                    .keyboardShortcut(.space, modifiers: [])
                check("Loop Playback", editor.looping) { editor.looping.toggle() }
                    .keyboardShortcut("l")
                Divider()
                Button("Reverse / Faster") { editor.shuttle(forward: false) }.keyboardShortcut("j", modifiers: [])
                Button("Stop") { editor.pause() }.keyboardShortcut("k", modifiers: [])
                Button("Forward / Faster") { editor.shuttle(forward: true) }.keyboardShortcut("l", modifiers: [])
                Divider()
            }
            .disabled(editor.isEmpty)
            Group {
                Button("Back One Frame") { editor.step(back: true, big: false) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("Forward One Frame") { editor.step(back: false, big: false) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("Back One Second") { editor.step(back: true, big: true) }
                    .keyboardShortcut(.leftArrow, modifiers: [.shift])
                Button("Forward One Second") { editor.step(back: false, big: true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.shift])
            }
            .disabled(editor.isEmpty)
            Divider()
            Button("Volume Up") { editor.changeVolume(by: 0.1) }.keyboardShortcut(.upArrow)
            Button("Volume Down") { editor.changeVolume(by: -0.1) }.keyboardShortcut(.downArrow)
            Button("Mute") { editor.toggleMute() }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
        CommandGroup(replacing: .help) {
            Button("Flatbed Help") {
                if let url = URL(string: "https://github.com/anthonymusicsmith/flatbed#readme") {
                    UIApplication.shared.open(url)
                }
            }
            .keyboardShortcut("?")
        }
    }
}
