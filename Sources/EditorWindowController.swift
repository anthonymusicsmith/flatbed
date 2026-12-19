import AppKit
import AVFoundation
import AVKit

/// Window that grabs the editing keys (I, O, Space, Delete, Esc, arrows)
/// before the player view does. Letters typed in Save panels are unaffected,
/// because those are separate windows.
final class EditorWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           keyHandler?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

/// Accepts video files dragged in from Finder and inserts them at the playhead.
final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        urls(sender).isEmpty ? [] : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let u = urls(sender)
        guard !u.isEmpty else { return false }
        onDrop?(u)
        return true
    }
    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

/// Cut / copy / paste between windows. Copying inside Flatbed keeps the
/// clip in memory (instant, nothing re-encoded). If the clipboard instead
/// holds video files copied in Finder, pasting inserts those files.
enum Clipboard {
    private static var segments: [Segment] = []
    private static var ourChangeCount = -1
    private static let marker = NSPasteboard.PasteboardType("org.flatbed.clip")

    static func put(_ segs: [Segment]) {
        segments = segs
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("Flatbed clip", forType: marker)
        ourChangeCount = pb.changeCount
    }

    static func get() -> [Segment]? {
        let pb = NSPasteboard.general
        if pb.changeCount == ourChangeCount, !segments.isEmpty { return segments }
        let urls = pb.readObjects(forClasses: [NSURL.self],
                                  options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let segs = urls.compactMap(Loader.wholeFile)
        return segs.isEmpty ? nil : segs
    }

    static var hasContent: Bool {
        let pb = NSPasteboard.general
        if pb.changeCount == ourChangeCount, !segments.isEmpty { return true }
        return pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
}

final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
                                    NSTableViewDataSource, NSTableViewDelegate {
    private let player = AVPlayer()
    private let playerView = AVPlayerView(frame: .zero)
    private let timeline = TimelineView(frame: .zero)
    private let status = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let placeholder = NSTextField(labelWithString: "Paste a clip (⌘V) or drop videos here")
    private var timeObserver: Any?
    private var pendingSeek: CMTime?

    // Marker sidebar: slides in on the left whenever there are markers.
    private let markerTable = NSTableView()
    private let markerScroll = NSScrollView()
    private var sidebarWidth: NSLayoutConstraint?
    private var highlightedMarker = -1
    private var markers: [CMTime] { videoDocument?.markers ?? [] }
    private var isSaving = false
    private weak var videoDocument: VideoDocument?

    /// The yellow range. I and O set its edges, Final Cut style.
    private var selection: CMTimeRange? {
        didSet { timeline.selection = selection; applyLoop(); updateStatus() }
    }

    /// Loop playback (⌘L): repeats the yellow range, or the whole video if
    /// nothing is selected.
    private var looping = false { didSet { applyLoop(); updateStatus() } }
    private var endObserver: NSObjectProtocol?

    init(document: VideoDocument) {
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
        window.minSize = NSSize(width: 480, height: 320)
        super.init(window: window)
        videoDocument = document
        shouldCascadeWindows = true
        window.delegate = self
        window.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }
        buildUI()
        document.onChange = { [weak self] in self?.documentChanged() }
        document.onMarkersChange = { [weak self] in
            self?.timeline.markers = self?.videoDocument?.markers ?? []
            self?.updateMarkerSidebar()
        }
        document.onSaveProgress = { [weak self] p in self?.showSaveProgress(p) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                      queue: .main) { [weak self] t in
            self?.timeline.playhead = t
            self?.updateStatus()
            self?.highlightCurrentMarker()
        }
        reload(keepTime: .zero)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func buildUI() {
        guard let window else { return }
        let content = DropView(frame: .zero)
        content.wantsLayer = true
        content.onDrop = { [weak self] urls in self?.insertFiles(urls) }
        window.contentView = content

        playerView.player = player
        playerView.controlsStyle = .inline
        playerView.showsFrameSteppingButtons = true

        placeholder.font = .systemFont(ofSize: 18, weight: .medium)
        placeholder.textColor = .secondaryLabelColor

        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true

        timeline.onSeek = { [weak self] t in self?.seek(t) }
        timeline.onSelect = { [weak self] r in self?.setSelection(r) }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("marker"))
        column.title = "Markers"
        markerTable.addTableColumn(column)
        markerTable.dataSource = self
        markerTable.delegate = self
        markerTable.rowHeight = 22
        markerTable.target = self
        markerTable.action = #selector(markerRowClicked(_:))
        markerTable.usesAlternatingRowBackgroundColors = true
        let rowMenu = NSMenu()
        rowMenu.addItem(NSMenuItem(title: "Remove Marker", action: #selector(removeClickedMarker(_:)),
                                   keyEquivalent: ""))
        markerTable.menu = rowMenu
        markerScroll.documentView = markerTable
        markerScroll.hasVerticalScroller = true
        markerScroll.isHidden = true

        for v in [markerScroll, playerView, placeholder, timeline, status, progress] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: content.topAnchor),
            markerScroll.topAnchor.constraint(equalTo: content.topAnchor),
            markerScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            markerScroll.bottomAnchor.constraint(equalTo: timeline.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: markerScroll.trailingAnchor),
            playerView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: timeline.topAnchor),

            placeholder.centerXAnchor.constraint(equalTo: playerView.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: playerView.centerYAnchor),

            timeline.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            timeline.heightAnchor.constraint(equalToConstant: 76),
            timeline.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -4),

            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            status.trailingAnchor.constraint(lessThanOrEqualTo: progress.leadingAnchor, constant: -8),

            progress.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            progress.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            progress.widthAnchor.constraint(equalToConstant: 160),
        ])
        let width = markerScroll.widthAnchor.constraint(equalToConstant: 0)
        width.isActive = true
        sidebarWidth = width
    }

    // MARK: - Marker sidebar

    private func updateMarkerSidebar() {
        markerTable.reloadData()
        highlightedMarker = -1
        highlightCurrentMarker()
        let show = !markers.isEmpty
        guard show == markerScroll.isHidden else { return }
        if show { markerScroll.isHidden = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            sidebarWidth?.animator().constant = show ? 150 : 0
        }, completionHandler: { [weak self] in
            if !show { self?.markerScroll.isHidden = true }
        })
    }

    /// Highlights the marker the playhead is on or has most recently passed.
    private func highlightCurrentMarker() {
        guard !markers.isEmpty else { return }
        let t = now + CMTime(value: 1, timescale: 600)
        let i = markers.lastIndex(where: { $0 <= t }) ?? -1
        guard i != highlightedMarker else { return }
        highlightedMarker = i
        if i >= 0 {
            markerTable.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            markerTable.scrollRowToVisible(i)
        } else {
            markerTable.deselectAll(nil)
        }
    }

    @objc private func markerRowClicked(_ sender: Any?) {
        let row = markerTable.clickedRow
        guard row >= 0, row < markers.count else { return }
        seek(markers[row])
        highlightedMarker = row
    }

    @objc private func removeClickedMarker(_ sender: Any?) {
        let row = markerTable.clickedRow
        guard let doc = videoDocument, row >= 0, row < markers.count else { return }
        var m = doc.markers
        m.remove(at: row)
        doc.setMarkers(m, actionName: "Remove Marker")
    }

    func numberOfRows(in tableView: NSTableView) -> Int { markers.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("markerCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let c = NSTableCellView()
            c.identifier = id
            let label = NSTextField(labelWithString: "")
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(label)
            c.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        if row < markers.count {
            cell.textField?.stringValue = "\(row + 1)    \(Self.format(markers[row]))"
        }
        return cell
    }

    // MARK: - Showing the document

    private var segments: [Segment] { videoDocument?.segments ?? [] }
    private var total: CMTime { Timeline.duration(segments) }

    private var now: CMTime {
        let t = player.currentTime()
        return t.isNumeric ? min(max(t, .zero), total) : .zero
    }

    private func documentChanged() {
        reload(keepTime: pendingSeek ?? now)
        pendingSeek = nil
    }

    private func reload(keepTime: CMTime) {
        let built = Timeline.build(segments)
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        player.replaceCurrentItem(with: item)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in self?.reachedEnd() }
        applyLoop()

        timeline.duration = total
        timeline.boundaries = Timeline.boundaries(segments)
        timeline.markers = (videoDocument?.markers ?? []).filter { $0 <= total }
        updateMarkerSidebar()
        timeline.setVideo(built.composition, videoComposition: built.videoComposition)
        if let s = selection, s.end > total { setSelection(nil) }
        placeholder.isHidden = !segments.isEmpty
        seek(min(keepTime, total))
    }

    private func seek(_ t: CMTime) {
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        timeline.playhead = t
        updateStatus()
    }

    private func setSelection(_ r: CMTimeRange?) {
        selection = r
    }

    private func updateStatus() {
        guard !isSaving else { return }
        guard !segments.isEmpty else { status.stringValue = ""; return }
        var s = "\(Self.format(now)) / \(Self.format(total))"
        if let r = selection {
            s += "     In \(Self.format(r.start))   Out \(Self.format(r.end))   (\(Self.format(r.duration)))"
        }
        if segments.count > 1 { s += "     \(segments.count) clips" }
        if looping { s += selection == nil ? "     Looping all" : "     Looping selection" }
        status.stringValue = s
    }

    private func showSaveProgress(_ p: Float?) {
        if let p {
            isSaving = true
            progress.isHidden = false
            progress.doubleValue = Double(p)
            status.stringValue = "Saving… \(Int(p * 100))%"
        } else {
            isSaving = false
            progress.isHidden = true
            updateStatus()
        }
    }

    static func format(_ t: CMTime) -> String {
        let secs = t.isNumeric ? max(0, t.seconds) : 0
        let m = Int(secs) / 60
        return String(format: "%d:%05.2f", m, secs - Double(m * 60))
    }

    // MARK: - Keys

    private func handleKey(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 51, 117: deleteSelection(nil)                  // delete, forward delete
        case 53: clearSelection(nil)                        // esc
        case 126: jumpToPrevious(nil)                       // up arrow
        case 125: jumpToNext(nil)                           // down arrow
        case 123: step(back: true, big: e.modifierFlags.contains(.shift))
        case 124: step(back: false, big: e.modifierFlags.contains(.shift))
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case " ": togglePlay(nil)
            case "i": markIn(nil)
            case "o": markOut(nil)
            case "f": toggleFill(nil)
            case "m": toggleMarker(nil)
            default: return false
            }
        }
        return true
    }

    private func step(back: Bool, big: Bool) {
        player.pause()
        if big {
            let delta = CMTime(seconds: 1, preferredTimescale: 600)
            seek(back ? max(.zero, now - delta) : min(total, now + delta))
        } else {
            player.currentItem?.step(byCount: back ? -1 : 1)
        }
    }

    // MARK: - Editing

    @objc(copy:) func copyClip(_ sender: Any?) {
        guard let r = selection else { NSSound.beep(); return }
        Clipboard.put(Timeline.extract(segments, r))
    }

    @objc(cut:) func cutClip(_ sender: Any?) {
        guard let r = selection else { NSSound.beep(); return }
        Clipboard.put(Timeline.extract(segments, r))
        remove(r, name: "Cut")
    }

    @objc func deleteSelection(_ sender: Any?) {
        guard let r = selection else { NSSound.beep(); return }
        remove(r, name: "Delete")
    }

    /// Pastes at the playhead (or over the selection), then parks the
    /// playhead at the end of what was pasted, so pressing ⌘V again
    /// keeps adding clips one after another.
    @objc(paste:) func pasteClip(_ sender: Any?) {
        guard let clip = Clipboard.get() else { NSSound.beep(); return }
        insert(clip, name: "Paste")
    }

    func insertFiles(_ urls: [URL]) {
        let segs = urls.compactMap(Loader.wholeFile)
        guard !segs.isEmpty else { NSSound.beep(); return }
        insert(segs, name: "Insert")
    }

    private func insert(_ clip: [Segment], name: String) {
        guard let doc = videoDocument else { return }
        let at = now
        setSelection(nil)
        let segs = Timeline.insert(clip, into: doc.segments, at: at)
        let d = Timeline.duration(clip)
        pendingSeek = at + d
        let markers = doc.markers.map { $0 > at ? $0 + d : $0 }
        doc.apply(segs, markers: markers, actionName: name)
    }

    private func remove(_ r: CMTimeRange, name: String) {
        guard let doc = videoDocument else { return }
        setSelection(nil)
        pendingSeek = r.start
        let markers = doc.markers
            .filter { !($0 >= r.start && $0 < r.end) }
            .map { $0 >= r.end ? $0 - r.duration : $0 }
        doc.apply(Timeline.remove(doc.segments, r), markers: markers, actionName: name)
    }

    @objc(selectAll:) func selectEverything(_ sender: Any?) {
        guard total > .zero else { return }
        setSelection(CMTimeRange(start: .zero, duration: total))
    }

    @objc func markIn(_ sender: Any?) {
        guard total > .zero else { return }
        // Like Final Cut: In starts the range at the playhead and keeps the
        // current Out (or runs to the end if the Out would come first).
        let t = min(now, total)
        guard t < total else { NSSound.beep(); return }
        var end = selection?.end ?? total
        if end <= t { end = total }
        selection = CMTimeRange(start: t, end: end)
    }

    @objc func markOut(_ sender: Any?) {
        guard total > .zero else { return }
        let t = min(now, total)
        guard t > .zero else { NSSound.beep(); return }
        var start = selection?.start ?? .zero
        if start >= t { start = .zero }
        selection = CMTimeRange(start: start, end: t)
    }

    @objc func clearSelection(_ sender: Any?) {
        setSelection(nil)
    }

    @objc func trimToSelection(_ sender: Any?) {
        guard let r = selection, let doc = videoDocument else { NSSound.beep(); return }
        setSelection(nil)
        pendingSeek = .zero
        let markers = doc.markers.filter { $0 >= r.start && $0 <= r.end }.map { $0 - r.start }
        doc.apply(Timeline.extract(doc.segments, r), markers: markers, actionName: "Trim")
    }

    /// F: flip the clip under the playhead (or every clip the yellow range
    /// touches) between fitting inside the frame and filling it, cropping
    /// the edges. No dialog; press again to undo the crop.
    @objc func toggleFill(_ sender: Any?) {
        guard let doc = videoDocument, !doc.segments.isEmpty else { return }
        var segs = doc.segments
        let targets: [Int]
        if let r = selection {
            targets = Timeline.indices(overlapping: r, in: segs)
        } else if let i = Timeline.index(at: now, in: segs) {
            targets = [i]
        } else {
            targets = []
        }
        guard !targets.isEmpty else { NSSound.beep(); return }
        let fill = !targets.allSatisfy { segs[$0].fill }
        for i in targets { segs[i].fill = fill }
        pendingSeek = now
        doc.apply(segs, actionName: fill ? "Fill Frame" : "Fit Frame")
    }

    private var clipUnderPlayheadFills: Bool {
        guard let i = Timeline.index(at: now, in: segments) else { return false }
        return segments[i].fill
    }

    // MARK: - Markers

    /// M adds a numbered marker at the playhead, or removes the one it's on.
    @objc func toggleMarker(_ sender: Any?) {
        guard let doc = videoDocument, total > .zero else { return }
        let t = now
        if let i = doc.markers.firstIndex(where: { abs(($0 - t).seconds) < 0.1 }) {
            var m = doc.markers
            m.remove(at: i)
            doc.setMarkers(m, actionName: "Remove Marker")
        } else {
            doc.setMarkers(doc.markers + [t], actionName: "Add Marker")
        }
    }

    /// ↑ / ↓ jump to the previous / next marker or clip join.
    @objc func jumpToPrevious(_ sender: Any?) { jump(forward: false) }
    @objc func jumpToNext(_ sender: Any?) { jump(forward: true) }

    private func jump(forward: Bool) {
        guard !segments.isEmpty else { return }
        let points = Timeline.boundaries(segments) + (videoDocument?.markers ?? [])
        let t = now
        let eps = CMTime(value: 1, timescale: 600)
        let target = forward ? points.filter { $0 > t + eps }.min()
                             : points.filter { $0 < t - eps }.max()
        guard let target else { NSSound.beep(); return }
        player.pause()
        seek(target)
    }

    @objc func toggleLoop(_ sender: Any?) {
        looping.toggle()
    }

    /// Stops playback at the end of the range while looping; the end
    /// notification then jumps back to the start.
    private func applyLoop() {
        player.currentItem?.forwardPlaybackEndTime = (looping ? selection?.end : nil) ?? .invalid
    }

    private func reachedEnd() {
        guard looping else { return }
        seek(selection?.start ?? .zero)
        player.play()
    }

    @objc func togglePlay(_ sender: Any?) {
        if player.rate == 0 {
            if looping, let r = selection, !(now >= r.start && now < r.end) {
                seek(r.start)
            } else if now >= total {
                seek(.zero)
            }
            player.play()
        } else {
            player.pause()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case Selector(("copy:")), Selector(("cut:")),
             #selector(deleteSelection(_:)), #selector(trimToSelection(_:)):
            return selection != nil
        case Selector(("paste:")):
            return Clipboard.hasContent
        case Selector(("selectAll:")), #selector(markIn(_:)), #selector(markOut(_:)),
             #selector(togglePlay(_:)):
            return !segments.isEmpty
        case #selector(toggleFill(_:)):
            item.state = clipUnderPlayheadFills ? .on : .off
            return !segments.isEmpty
        case #selector(toggleLoop(_:)):
            item.state = looping ? .on : .off
            return !segments.isEmpty
        case #selector(clearSelection(_:)):
            return selection != nil
        default:
            return true
        }
    }

    // MARK: - Window

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        videoDocument?.undoManager
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let o = timeObserver { player.removeTimeObserver(o) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }
}
