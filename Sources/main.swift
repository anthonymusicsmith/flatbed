import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.addItem(top)
            return menu
        }
        func item(_ title: String, _ action: String?, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action.map { Selector(($0)) }, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let sep = { NSMenuItem.separator() }

        _ = submenu("Flatbed", [
            item("About Flatbed", "orderFrontStandardAboutPanel:"),
            sep(),
            item("Hide Flatbed", "hide:", "h"),
            item("Hide Others", "hideOtherApplications:", "h", [.command, .option]),
            item("Show All", "unhideAllApplications:"),
            sep(),
            item("Quit Flatbed", "terminate:", "q"),
        ])
        _ = submenu("File", [
            item("New", "newDocument:", "n"),
            item("Open…", "openDocument:", "o"),
            sep(),
            item("Close", "performClose:", "w"),
            item("Save", "saveDocument:", "s"),
            item("Save As…", "saveDocumentAs:", "s", [.command, .shift]),
            item("Revert to Saved", "revertDocumentToSaved:"),
            sep(),
            item("Extract to New Window", "extractToNewWindow:", "e"),
            item("Save Frame as PNG", "saveFrame:", "s", [.command, .option]),
            item("Save Smaller Copy (720p MP4)", "saveSmallerCopy:"),
            item("Save Audio Only (M4A)", "saveAudioOnly:"),
        ])
        _ = submenu("Edit", [
            item("Undo", "undo:", "z"),
            item("Redo", "redo:", "z", [.command, .shift]),
            sep(),
            item("Cut", "cut:", "x"),
            item("Copy", "copy:", "c"),
            item("Paste", "paste:", "v"),
            item("Copy Frame", "copyFrame:", "c", [.command, .shift]),
            item("Delete  (⌫)", "deleteSelection:"),
            item("Select All", "selectAll:", "a"),
            sep(),
            item("Mark In  (I)", "markIn:"),
            item("Mark Out  (O)", "markOut:"),
            item("Clear Selection  (Esc)", "clearSelection:"),
            item("Set In / Out Times…", "setExactTimes:", "i", [.command, .option]),
            item("Trim to Selection", "trimToSelection:", "t"),
            sep(),
            item("Add / Remove Marker  (M)", "toggleMarker:"),
            item("Previous Marker or Join  (↑)", "jumpToPrevious:"),
            item("Next Marker or Join  (↓)", "jumpToNext:"),
        ])
        _ = submenu("Clip", [
            item("Fill Frame  (F)", "toggleFill:"),
            sep(),
            item("Match Volume", "toggleAutoLevel:"),
            item("Clip Sound Off", "toggleClipSound:"),
            item("Remove Music", "removeMusic:"),
        ])
        _ = submenu("View", [
            item("Play / Pause  (Space)", "togglePlay:"),
            item("Loop Playback", "toggleLoop:", "l"),
            item("Reverse / Faster  (J)", nil),
            item("Stop  (K)", nil),
            item("Forward / Faster  (L)", nil),
            sep(),
            item("Volume Up", "volumeUp:", "\u{F700}"),
            item("Volume Down", "volumeDown:", "\u{F701}"),
            item("Mute", "toggleMute:", "\u{F701}", [.command, .option]),
            sep(),
            item("Enter Full Screen", "toggleFullScreen:", "f", [.command, .control]),
        ])
        let windowMenu = submenu("Window", [
            item("Minimize", "performMiniaturize:", "m"),
            item("Zoom", "performZoom:"),
            sep(),
            item("Bring All to Front", "arrangeInFront:"),
        ])
        NSApplication.shared.windowsMenu = windowMenu
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = MainMenu.build()
app.run()
