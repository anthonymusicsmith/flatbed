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

/// Sits over the video. When the clip under the playhead is cropped (filled),
/// dragging the picture slides it to choose which part stays in frame;
/// double-click re-centres it. Otherwise clicks pass straight through.
final class CropDragView: NSView {
    var canDrag: ((NSPoint) -> Bool)?
    var onBegin: (() -> Bool)?
    var onDrag: ((CGSize) -> Void)?
    var onEnd: (() -> Void)?
    var onReset: (() -> Void)?
    private var start: NSPoint?
    private var showingHand = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard bounds.contains(p), canDrag?(p) == true else { return nil }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if canDrag?(p) == true {
            NSCursor.openHand.set()
            showingHand = true
        } else if showingHand {
            NSCursor.arrow.set()
            showingHand = false
        }
    }

    override func mouseExited(with event: NSEvent) {
        if showingHand { NSCursor.arrow.set(); showingHand = false }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        guard onBegin?() == true else { return }
        start = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = start else { return }
        let p = convert(event.locationInWindow, from: nil)
        onDrag?(CGSize(width: p.x - s.x, height: -(p.y - s.y)))   // +y = dragged down
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        NSCursor.openHand.set()
        onEnd?()
    }
}

final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
                                    NSTableViewDataSource, NSTableViewDelegate {
    private let player = AVPlayer()
    private let playerView = AVPlayerView(frame: .zero)
    private let cropOverlay = CropDragView(frame: .zero)
    private var renderSize: CGSize = .zero
    private var currentBuild: Timeline.Built?
    private var flashMessage: String?
    private var flashTimer: Timer?
    private var cropDrag: (index: Int, start: CGPoint, segs: [Segment], latest: CGPoint)?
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
        loudnessObserver = NotificationCenter.default.addObserver(
            forName: Loudness.updated, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAudioMix() }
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
        status.addGestureRecognizer(NSClickGestureRecognizer(target: self,
                                                             action: #selector(setExactTimes(_:))))

        status.toolTip = "Click to set exact In and Out times"
        status.setAccessibilityRole(.button)
        status.setAccessibilityHelp("Sets exact In and Out times")

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true

        timeline.onSeek = { [weak self] t in self?.seek(t) }
        timeline.onSelect = { [weak self] r in self?.setSelection(r) }
        timeline.onSelectClip = { [weak self] t in self?.selectClip(at: t) }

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

        cropOverlay.canDrag = { [weak self] p in self?.canDragCrop(at: p) ?? false }
        cropOverlay.onBegin = { [weak self] in self?.beginCropDrag() ?? false }
        cropOverlay.onDrag = { [weak self] d in self?.cropDragged(by: d) }
        cropOverlay.onEnd = { [weak self] in self?.endCropDrag() }
        cropOverlay.onReset = { [weak self] in self?.recentreCrop() }

        for v in [markerScroll, playerView, cropOverlay, placeholder, timeline, status, progress] as [NSView] {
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

            cropOverlay.topAnchor.constraint(equalTo: playerView.topAnchor),
            cropOverlay.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            cropOverlay.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),
            cropOverlay.bottomAnchor.constraint(equalTo: playerView.bottomAnchor, constant: -60),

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

    // MARK: - Dragging a crop

    /// The clip under the playhead, if it's cropped with room to slide.
    private func croppableClipIndex() -> Int? {
        guard renderSize.width > 0, let i = Timeline.index(at: now, in: segments) else { return nil }
        let ov = Timeline.cropOverflow(segments[i], renderSize: renderSize)
        return (ov.width > 1 || ov.height > 1) ? i : nil
    }

    private func canDragCrop(at p: NSPoint) -> Bool {
        guard croppableClipIndex() != nil else { return false }
        return playerView.videoBounds.contains(cropOverlay.convert(p, to: playerView))
    }

    private func beginCropDrag() -> Bool {
        guard let i = croppableClipIndex() else { return false }
        player.pause()
        cropDrag = (i, segments[i].cropOffset, segments, segments[i].cropOffset)
        return true
    }

    private func cropDragged(by delta: CGSize) {
        guard var d = cropDrag else { return }
        let shown = playerView.videoBounds
        guard renderSize.width > 0, shown.width > 0 else { return }
        let k = shown.width / renderSize.width                  // screen points per output pixel
        let ov = Timeline.cropOverflow(d.segs[d.index], renderSize: renderSize)
        var off = d.start
        if ov.width > 0 { off.x = max(-1, min(1, d.start.x + (delta.width / k) / (ov.width / 2))) }
        if ov.height > 0 { off.y = max(-1, min(1, d.start.y + (delta.height / k) / (ov.height / 2))) }
        d.latest = off
        cropDrag = d
        // Live preview: swap in a new frame layout without reloading the video.
        var segs = d.segs
        segs[d.index].cropOffset = off
        player.currentItem?.videoComposition = Timeline.build(segs).videoComposition
        player.seek(to: now, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func endCropDrag() {
        guard let d = cropDrag, let doc = videoDocument else { return }
        cropDrag = nil
        guard d.latest != d.start else { return }
        var segs = d.segs
        segs[d.index].cropOffset = d.latest
        pendingSeek = now
        doc.apply(segs, actionName: "Move Crop")
    }

    private func recentreCrop() {
        guard let doc = videoDocument, let i = croppableClipIndex(),
              segments[i].cropOffset != .zero else { return }
        var segs = doc.segments
        segs[i].cropOffset = .zero
        pendingSeek = now
        doc.apply(segs, actionName: "Center Crop")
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
        let built = Timeline.build(segments, music: videoDocument?.music ?? [])
        currentBuild = built
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        item.audioMix = built.audioMix
        renderSize = built.videoComposition?.renderSize ?? .zero
        for seg in segments where seg.autoLevel { Loudness.shared.measureIfNeeded(seg.asset) }
        player.replaceCurrentItem(with: item)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in self?.reachedEnd() }
        applyLoop()

        timeline.duration = total
        timeline.boundaries = Timeline.boundaries(segments)
        timeline.markers = (videoDocument?.markers ?? []).filter { $0 <= total }
        timeline.musicRanges = (videoDocument?.music ?? []).compactMap { m in
            let length = min(m.duration, total - m.at)
            return length > .zero ? CMTimeRange(start: m.at, duration: length) : nil
        }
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
        let rate = player.rate
        if rate != 0 && rate != 1 {
            s += rate < 0 ? "     ◀◀ \(Int(-rate))×" : "     ▶▶ \(Int(rate))×"
        }
        if player.isMuted { s += "     Muted" }
        if let flashMessage { s += "     \(flashMessage)" }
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
            case "j": shuttleBack(nil)
            case "k": stopPlayback(nil)
            case "l": shuttleForward(nil)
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

    private func insert(_ incoming: [Segment], name: String) {
        guard let doc = videoDocument else { return }
        let at = now
        // Sound-only files (music, voiceover) go under the video at the
        // playhead instead of being inserted as black clips.
        let audioOnly = incoming.filter { $0.asset.tracks(withMediaType: .video).isEmpty }
        let clip = incoming.filter { !$0.asset.tracks(withMediaType: .video).isEmpty }
        if !audioOnly.isEmpty {
            guard !doc.segments.isEmpty else {
                flash("Add a video first, then drop music onto it")
                return
            }
            let added = audioOnly.map { MusicClip(asset: $0.asset, at: min(at, total)) }
            doc.setMusic(doc.music + added, actionName: audioOnly.count == 1 ? "Add Music" : "Add Audio")
            flash("Added sound at \(Self.format(at))")
        }
        guard !clip.isEmpty else { return }
        setSelection(nil)
        let segs = Timeline.insert(clip, into: doc.segments, at: at)
        let d = Timeline.duration(clip)
        pendingSeek = at + d
        let markers = doc.markers.map { $0 > at ? $0 + d : $0 }
        doc.apply(segs, markers: markers, music: MusicEdits.inserting(doc.music, d, at: at), actionName: name)
    }

    private func remove(_ r: CMTimeRange, name: String) {
        guard let doc = videoDocument else { return }
        setSelection(nil)
        pendingSeek = r.start
        let markers = doc.markers
            .filter { !($0 >= r.start && $0 < r.end) }
            .map { $0 >= r.end ? $0 - r.duration : $0 }
        doc.apply(Timeline.remove(doc.segments, r), markers: markers,
                  music: MusicEdits.removing(doc.music, r), actionName: name)
    }

    /// Double-click a clip on the strip to select all of it.
    private func selectClip(at t: CMTime) {
        guard let i = Timeline.index(at: t, in: segments) else { return }
        let b = Timeline.boundaries(segments)
        setSelection(CMTimeRange(start: b[i], end: b[i + 1]))
        seek(b[i])
        flash("Clip \(i + 1) selected")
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
        doc.apply(Timeline.extract(doc.segments, r), markers: markers,
                  music: MusicEdits.trimming(doc.music, to: r), actionName: "Trim")
    }

    /// F: flip the clip under the playhead (or every clip the yellow range
    /// touches) between fitting inside the frame and filling it, cropping
    /// the edges. No dialog; press again to undo the crop.
    // MARK: - Sound

    /// Switches the sound off (or back on) for the clip under the playhead,
    /// or every clip the yellow range touches.
    @objc func toggleClipSound(_ sender: Any?) {
        guard let doc = videoDocument, !doc.segments.isEmpty else { return }
        var segs = doc.segments
        let targets = selection.map { Timeline.indices(overlapping: $0, in: segs) }
            ?? Timeline.index(at: now, in: segs).map { [$0] } ?? []
        guard !targets.isEmpty else { NSSound.beep(); return }
        let mute = !targets.allSatisfy { segs[$0].muted }
        for i in targets { segs[i].muted = mute }
        pendingSeek = now
        doc.apply(segs, actionName: mute ? "Remove Clip Sound" : "Restore Clip Sound")
        flash(mute ? "Clip sound off" : "Clip sound on")
    }

    @objc func musicLouder(_ sender: Any?) { changeMusicVolume(0.1) }
    @objc func musicQuieter(_ sender: Any?) { changeMusicVolume(-0.1) }

    private func changeMusicVolume(_ delta: Float) {
        guard let doc = videoDocument, !doc.music.isEmpty else { return }
        pendingSeek = now
        let music = MusicEdits.changingVolume(doc.music, by: delta)
        doc.setMusic(music, actionName: "Music Volume")
        flash("Music \(Int(((music.first?.volume ?? 1) * 100).rounded()))%")
    }

    @objc func removeMusic(_ sender: Any?) {
        guard let doc = videoDocument, !doc.music.isEmpty else { return }
        pendingSeek = now
        doc.setMusic([], actionName: "Remove Music")
    }

    private var clipUnderPlayheadMuted: Bool {
        guard let i = Timeline.index(at: now, in: segments) else { return false }
        return segments[i].muted
    }

    // MARK: - Exporting copies (no dialogs)

    private var exporting: AVAssetExportSession?
    private var loudnessObserver: NSObjectProtocol?

    /// A loudness measurement finished: update the volume matching without
    /// interrupting playback.
    private func refreshAudioMix() {
        guard !segments.isEmpty, let item = player.currentItem else { return }
        let built = Timeline.build(segments, music: videoDocument?.music ?? [])
        currentBuild = built
        item.audioMix = built.audioMix
    }

    /// Clip → Match Volume: on by default; switch it off for a clip that
    /// should keep its own level.
    @objc func toggleAutoLevel(_ sender: Any?) {
        guard let doc = videoDocument, !doc.segments.isEmpty else { return }
        var segs = doc.segments
        let targets = selection.map { Timeline.indices(overlapping: $0, in: segs) }
            ?? Timeline.index(at: now, in: segs).map { [$0] } ?? []
        guard !targets.isEmpty else { NSSound.beep(); return }
        let on = !targets.allSatisfy { segs[$0].autoLevel }
        for i in targets { segs[i].autoLevel = on }
        pendingSeek = now
        doc.apply(segs, actionName: on ? "Match Volume" : "Keep Original Volume")
        flash(on ? "Volume matched" : "Original volume")
    }

    /// A file next to the video (or on the Desktop for a new window) that
    /// doesn't overwrite anything.
    private func siblingURL(suffix: String, ext: String) -> URL {
        let fm = FileManager.default
        let folder = videoDocument?.fileURL?.deletingLastPathComponent()
            ?? fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let base = videoDocument?.fileURL?.deletingPathExtension().lastPathComponent ?? "Flatbed"
        var url = folder.appendingPathComponent("\(base) \(suffix).\(ext)")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(suffix) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Saves just the soundtrack as an M4A.
    // MARK: - Open With

    private var openWithPending: URL?

    /// File → Open With → an app: saves any changes first (asking where, for
    /// a new window), then opens the file in that app.
    @objc func openWithApp(_ sender: Any?) {
        guard let app = (sender as? NSMenuItem)?.representedObject as? URL,
              let doc = videoDocument, !doc.segments.isEmpty else { NSSound.beep(); return }
        if let url = doc.fileURL, !doc.isDocumentEdited {
            open(url, in: app)
            return
        }
        openWithPending = app
        doc.save(withDelegate: self, didSave: #selector(document(_:didSave:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ doc: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard let app = openWithPending else { return }
        openWithPending = nil
        guard didSave, let url = doc.fileURL else { return }
        open(url, in: app)
    }

    private func open(_ url: URL, in app: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.flash("Couldn't open it: \(error.localizedDescription)") }
        }
        flash("Opening in \(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""))")
    }

    @objc func saveAudioOnly(_ sender: Any?) {
        exportCopy(preset: AVAssetExportPresetAppleM4A, fileType: .m4a,
                   url: siblingURL(suffix: "audio", ext: "m4a"), audioOnly: true)
    }

    private func exportCopy(preset: String, fileType: AVFileType, url: URL, audioOnly: Bool) {
        guard exporting == nil, !segments.isEmpty else { NSSound.beep(); return }
        let built = Timeline.build(segments, music: videoDocument?.music ?? [])
        if audioOnly, built.composition.tracks(withMediaType: .audio).isEmpty {
            flash("This video has no sound to save")
            return
        }
        guard let session = AVAssetExportSession(asset: built.composition, presetName: preset) else {
            flash("Couldn't prepare that copy")
            return
        }
        session.outputURL = url
        session.outputFileType = fileType
        if !audioOnly { session.videoComposition = built.videoComposition }
        session.audioMix = built.audioMix
        exporting = session
        let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.showSaveProgress(session.progress)
        }
        session.exportAsynchronously {
            DispatchQueue.main.async { [weak self] in
                timer.invalidate()
                self?.exporting = nil
                self?.showSaveProgress(nil)
                if session.status == .completed {
                    self?.flash("Saved \(url.lastPathComponent)")
                } else {
                    self?.flash("Couldn't save the copy: \(session.error?.localizedDescription ?? "unknown error")")
                }
            }
        }
    }

    // MARK: - Typing exact times

    private var timesPopover: NSPopover?

    /// ⌥⌘I, or click the status bar: type exact In and Out times.
    @objc func setExactTimes(_ sender: Any?) {
        guard total > .zero else { return }
        let start = selection?.start ?? now
        let end = selection?.end ?? total
        let vc = TimesViewController(inText: Self.format(start), outText: Self.format(end)) { [weak self] i, o in
            self?.applyTimes(i, o)
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = vc
        vc.onClose = { [weak pop] in pop?.close() }
        pop.show(relativeTo: status.bounds, of: status, preferredEdge: .maxY)
        timesPopover = pop
    }

    private func applyTimes(_ i: CMTime, _ o: CMTime) {
        let start = max(.zero, min(i, total))
        let end = max(.zero, min(o, total))
        guard end > start else { NSSound.beep(); return }
        selection = CMTimeRange(start: start, end: end)
        player.pause()
        seek(start)
    }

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

    // MARK: - J / K / L shuttle

    /// L plays forward; pressing it again goes 2×, 4×, 8×. J does the same
    /// in reverse. K (or Space) stops.
    @objc func shuttleBack(_ sender: Any?) { shuttle(forward: false) }
    @objc func shuttleForward(_ sender: Any?) { shuttle(forward: true) }
    @objc func stopPlayback(_ sender: Any?) { player.pause(); updateStatus() }

    private func shuttle(forward: Bool) {
        let r = player.rate
        var next: Float
        if forward {
            next = r > 0 ? min(r * 2, 8) : 1
            if r <= 0, now >= total { seek(.zero) }
        } else {
            guard player.currentItem?.canPlayReverse == true else {
                step(back: true, big: true)
                return
            }
            next = r < 0 ? max(r * 2, -8) : -1
        }
        player.rate = next
        updateStatus()
    }

    // MARK: - Volume

    @objc func toggleMute(_ sender: Any?) {
        player.isMuted.toggle()
        flash(player.isMuted ? "Sound off" : "Sound on")
    }

    @objc func volumeUp(_ sender: Any?) { changeVolume(by: 0.1) }
    @objc func volumeDown(_ sender: Any?) { changeVolume(by: -0.1) }

    private func changeVolume(by delta: Float) {
        player.isMuted = false
        player.volume = max(0, min(1, player.volume + delta))
        flash("Volume \(Int((player.volume * 100).rounded()))%")
    }

    /// A short message in the status bar that clears itself.
    private func flash(_ message: String) {
        flashMessage = message
        updateStatus()
        flashTimer?.invalidate()
        flashTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            self?.flashMessage = nil
            self?.updateStatus()
        }
    }

    // MARK: - Extract and frames

    /// ⌘E: the yellow range (or the whole thing) opens in its own new
    /// window, ready to save as a separate file.
    @objc func extractToNewWindow(_ sender: Any?) {
        guard !segments.isEmpty else { NSSound.beep(); return }
        let r = selection ?? CMTimeRange(start: .zero, duration: total)
        let clip = Timeline.extract(segments, r)
        let markers = (videoDocument?.markers ?? [])
            .filter { $0 >= r.start && $0 <= r.end }.map { $0 - r.start }
        do {
            let doc = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
            guard let video = doc as? VideoDocument else { return }
            video.apply(clip, markers: markers, actionName: "Extract")
        } catch {
            _ = presentError(error)
        }
    }

    private func grabFrame() -> CGImage? {
        guard let built = currentBuild else { return nil }
        let gen = AVAssetImageGenerator(asset: built.composition)
        gen.videoComposition = built.videoComposition
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try? gen.copyCGImage(at: now, actualTime: nil)
    }

    /// ⇧⌘C: copies the frame under the playhead as a picture.
    @objc func copyFrame(_ sender: Any?) {
        guard let image = grabFrame() else { NSSound.beep(); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([NSImage(cgImage: image, size: .zero)])
        flash("Frame copied")
    }

    /// ⌥⌘S: saves the frame under the playhead as a PNG next to the video
    /// (or on the Desktop for a new window). No dialog.
    @objc func saveFrame(_ sender: Any?) {
        guard let image = grabFrame(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            NSSound.beep(); return
        }
        let fm = FileManager.default
        let folder = videoDocument?.fileURL?.deletingLastPathComponent()
            ?? fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let base = videoDocument?.fileURL?.deletingPathExtension().lastPathComponent ?? "Flatbed"
        let stamp = Self.format(now).replacingOccurrences(of: ":", with: "m") + "s"
        var url = folder.appendingPathComponent("\(base) frame \(stamp).png")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) frame \(stamp) \(n).png")
            n += 1
        }
        do {
            try png.write(to: url)
            flash("Saved \(url.lastPathComponent)")
        } catch {
            _ = presentError(error)
        }
    }

    @objc func togglePlay(_ sender: Any?) {
        if player.rate == 0 {
            if let r = selection, !(now >= r.start && now < r.end) {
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
        case #selector(toggleMute(_:)):
            item.state = player.isMuted ? .on : .off
            return true
        case #selector(extractToNewWindow(_:)), #selector(copyFrame(_:)), #selector(saveFrame(_:)):
            return !segments.isEmpty
        case Selector(("copy:")), Selector(("cut:")),
             #selector(deleteSelection(_:)), #selector(trimToSelection(_:)):
            return selection != nil
        case Selector(("paste:")):
            return Clipboard.hasContent
        case Selector(("selectAll:")), #selector(markIn(_:)), #selector(markOut(_:)),
             #selector(togglePlay(_:)), #selector(toggleMarker(_:)),
             #selector(shuttleBack(_:)), #selector(stopPlayback(_:)), #selector(shuttleForward(_:)):
            return !segments.isEmpty
        case #selector(toggleAutoLevel(_:)):
            if let i = Timeline.index(at: now, in: segments) {
                item.state = segments[i].autoLevel ? .on : .off
            }
            return !segments.isEmpty
        case #selector(toggleClipSound(_:)):
            item.state = clipUnderPlayheadMuted ? .on : .off
            return !segments.isEmpty
        case #selector(removeMusic(_:)), #selector(musicQuieter(_:)):
            return !(videoDocument?.music.isEmpty ?? true)
        case #selector(musicLouder(_:)):
            return videoDocument?.music.contains { $0.volume < 0.999 } ?? false
        case #selector(openWithApp(_:)):
            return !segments.isEmpty
        case #selector(saveAudioOnly(_:)):
            return !segments.isEmpty && exporting == nil
        case #selector(setExactTimes(_:)):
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
        if let loudnessObserver { NotificationCenter.default.removeObserver(loudnessObserver) }
        loudnessObserver = nil
    }
}

/// The little In / Out box. Accepts 1:23.4, 83.4 or 1:02:03.5. Return sets it.
final class TimesViewController: NSViewController {
    private let inField = NSTextField()
    private let outField = NSTextField()
    private let onSet: (CMTime, CMTime) -> Void
    var onClose: (() -> Void)?

    init(inText: String, outText: String, onSet: @escaping (CMTime, CMTime) -> Void) {
        self.onSet = onSet
        super.init(nibName: nil, bundle: nil)
        inField.stringValue = inText
        outField.stringValue = outText
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        for f in [inField, outField] {
            f.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            f.alignment = .right
            f.widthAnchor.constraint(equalToConstant: 90).isActive = true
        }
        let set = NSButton(title: "Set", target: self, action: #selector(apply))
        set.keyEquivalent = "\r"
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "In"), inField],
            [NSTextField(labelWithString: "Out"), outField],
            [NSGridCell.emptyContentView, set],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.cell(for: set)?.xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            grid.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
        ])
        view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(inField)
    }

    @objc private func apply() {
        guard let i = Self.parse(inField.stringValue), let o = Self.parse(outField.stringValue) else {
            NSSound.beep(); return
        }
        onSet(i, o)
        onClose?()
    }

    static func parse(_ text: String) -> CMTime? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for p in parts {
            guard let v = Double(p), v >= 0 else { return nil }
            seconds = seconds * 60 + v
        }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }
}
