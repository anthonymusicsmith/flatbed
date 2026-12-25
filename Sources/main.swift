import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    @objc func openHelp(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/anthonymusicsmith/flatbed#readme")!)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Shows single-key shortcuts (Space, I, O…) in the menus the standard way,
/// at the right edge. They're only set while a menu is open: the window handles
/// the keys itself, and a permanent menu shortcut would steal typing in text boxes.
final class PlainKeys: NSObject, NSMenuDelegate {
    static let shared = PlainKeys()
    var keys: [NSMenuItem: String] = [:]

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items { if let k = keys[item] { item.keyEquivalent = k } }
    }

    func menuDidClose(_ menu: NSMenu) {
        for item in menu.items where keys[item] != nil { item.keyEquivalent = "" }
    }
}

/// File → Open Recent.
final class RecentMenu: NSObject, NSMenuDelegate {
    static let shared = RecentMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in NSDocumentController.shared.recentDocumentURLs {
            let name = FileManager.default.displayName(atPath: url.path)
            let item = NSMenuItem(title: name, action: #selector(open(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(NSMenuItem(title: "Clear Menu",
                                action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: ""))
    }

    @objc private func open(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}

/// Fills File → Open With each time it opens, with every app that can open
/// the current video (Permute, Compressor, QuickTime…), default app first.
final class OpenWithMenu: NSObject, NSMenuDelegate {
    static let shared = OpenWithMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let doc = NSDocumentController.shared.currentDocument
        let apps: [URL]
        if let url = doc?.fileURL {
            apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        } else {
            apps = NSWorkspace.shared.urlsForApplications(toOpen: UTType.quickTimeMovie)
        }
        let mine = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        for app in apps {
            let id = Bundle(url: app)?.bundleIdentifier ?? app.path
            guard id != mine, seen.insert(id).inserted else { continue }
            let name = FileManager.default.displayName(atPath: app.path)
                .replacingOccurrences(of: ".app", with: "")
            let item = NSMenuItem(title: name, action: Selector(("openWithApp:")), keyEquivalent: "")
            item.representedObject = app
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            let none = NSMenuItem(title: "No other apps can open this", action: nil, keyEquivalent: "")
            menu.addItem(none)
        }
    }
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
        /// A command with a single-key shortcut.
        func plain(_ title: String, _ action: String, _ key: String) -> NSMenuItem {
            let i = item(title, action, "", [])
            PlainKeys.shared.keys[i] = key
            return i
        }
        func filled(_ title: String, by delegate: NSMenuDelegate) -> NSMenuItem {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            menu.delegate = delegate
            top.submenu = menu
            return top
        }
        let sep = { NSMenuItem.separator() }
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApplication.shared.servicesMenu = services.submenu

        _ = submenu("Flatbed", [
            item("About Flatbed", "orderFrontStandardAboutPanel:"),
            sep(),
            services,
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
            filled("Open Recent", by: RecentMenu.shared),
            sep(),
            item("Close", "performClose:", "w"),
            item("Save", "saveDocument:", "s"),
            item("Save As…", "saveDocumentAs:", "s", [.command, .shift]),
            item("Revert to Saved", "revertDocumentToSaved:"),
            sep(),
            item("Extract to New Window", "extractToNewWindow:", "e"),
            item("Save Frame as PNG", "saveFrame:", "s", [.command, .option]),
            item("Save Audio Only (M4A)", "saveAudioOnly:"),
            sep(),
            filled("Open With", by: OpenWithMenu.shared),
        ])
        let edit = submenu("Edit", [
            item("Undo", "undo:", "z"),
            item("Redo", "redo:", "z", [.command, .shift]),
            sep(),
            item("Cut", "cut:", "x"),
            item("Copy", "copy:", "c"),
            item("Paste", "paste:", "v"),
            plain("Delete", "deleteSelection:", "\u{8}"),
            item("Select All", "selectAll:", "a"),
            sep(),
            item("Copy Frame", "copyFrame:", "c", [.command, .shift]),
            item("Trim to Selection", "trimToSelection:", "t"),
        ])
        _ = submenu("View", [
            item("Enter Full Screen", "toggleFullScreen:", "f", [.command, .control]),
        ])
        let mark = submenu("Mark", [
            plain("Mark In", "markIn:", "i"),
            plain("Mark Out", "markOut:", "o"),
            item("Set In / Out Times…", "setExactTimes:", "i", [.command, .option]),
            plain("Clear Selection", "clearSelection:", "\u{1b}"),
            sep(),
            plain("Add / Remove Marker", "toggleMarker:", "m"),
            plain("Previous Marker or Join", "jumpToPrevious:", "\u{F700}"),
            plain("Next Marker or Join", "jumpToNext:", "\u{F701}"),
        ])
        let clip = submenu("Clip", [
            plain("Fill Frame", "toggleFill:", "f"),
            sep(),
            item("Match Volume", "toggleAutoLevel:"),
            item("Clip Sound Off", "toggleClipSound:"),
            item("Music Louder", "musicLouder:"),
            item("Music Quieter", "musicQuieter:"),
            item("Remove Music", "removeMusic:"),
        ])
        let playback = submenu("Playback", [
            plain("Play / Pause", "togglePlay:", " "),
            item("Loop Playback", "toggleLoop:", "l"),
            sep(),
            plain("Reverse / Faster", "shuttleBack:", "j"),
            plain("Stop", "stopPlayback:", "k"),
            plain("Forward / Faster", "shuttleForward:", "l"),
            sep(),
            item("Volume Up", "volumeUp:", "\u{F700}"),
            item("Volume Down", "volumeDown:", "\u{F701}"),
            item("Mute", "toggleMute:", "\u{F701}", [.command, .option]),
        ])
        for menu in [edit, mark, clip, playback] { menu.delegate = PlainKeys.shared }
        let windowMenu = submenu("Window", [
            item("Minimize", "performMiniaturize:", "m"),
            item("Zoom", "performZoom:"),
            sep(),
            item("Bring All to Front", "arrangeInFront:"),
        ])
        NSApplication.shared.windowsMenu = windowMenu
        NSApplication.shared.helpMenu = submenu("Help", [
            item("Flatbed Help", "openHelp:", "?"),
        ])
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = MainMenu.build()
app.run()
