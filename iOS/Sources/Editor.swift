import AVFoundation
import Photos
import SwiftUI
import UIKit

/// A piece you copied, waiting in the tray. Tap it to paste at the playhead.
struct TrayClip: Identifiable {
    let id = UUID()
    let segments: [Segment]
    var thumbnail: UIImage?
    var duration: CMTime { Timeline.duration(segments) }
}

/// The iPhone/iPad editor. Same engine as the Mac app (Timeline.swift and
/// AudioLevel.swift): the video is a list of pieces of source files, so
/// editing is instant and nothing is re-encoded until you save to Photos.
final class Editor: ObservableObject {
    @Published private(set) var segments: [Segment] = []
    @Published private(set) var markers: [CMTime] = []
    @Published private(set) var music: [MusicClip] = []
    @Published private(set) var playhead: CMTime = .zero
    @Published private(set) var isPlaying = false
    @Published private(set) var buildID = UUID()
    @Published var inPoint: CMTime?
    @Published var outPoint: CMTime?
    @Published var tray: [TrayClip] = []
    @Published private(set) var saveProgress: Double?
    @Published var isImporting = false
    @Published var alert: String?
    @Published var toast: String?
    @Published var looping = false {
        didSet {
            applyLoop()
            if looping { flash(selection == nil ? "Looping the whole video" : "Looping the selection") }
        }
    }

    let player = AVPlayer()
    private(set) var currentBuild: Timeline.Built?
    private(set) var renderSize: CGSize = .zero

    private struct Snapshot {
        var segments: [Segment]
        var markers: [CMTime]
        var music: [MusicClip]
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loudnessObserver: NSObjectProtocol?
    private var thumbnailers: [UUID: AVAssetImageGenerator] = [:]
    private var toastWork: DispatchWorkItem?

    var total: CMTime { Timeline.duration(segments) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isEmpty: Bool { segments.isEmpty }

    var selection: CMTimeRange? {
        guard let i = inPoint, let o = outPoint, o > i else { return nil }
        return CMTimeRange(start: i, end: o)
    }

    /// Debug trace of play/pause changes (read by the automated demo check).
    static var rateLog: [String] = []
    private var rateObservation: NSKeyValueObservation?

    init() {
        NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { n in
            let reason = (n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason)?.rawValue ?? "none"
            Editor.rateLog.append("rateDidChange reason=\(reason) rate=\(self.player.rate) control=\(self.player.timeControlStatus.rawValue) waiting=\(self.player.reasonForWaitingToPlay?.rawValue ?? "-")")
        }
        for name in [AVPlayerItem.failedToPlayToEndTimeNotification, AVPlayerItem.newErrorLogEntryNotification,
                     AVPlayerItem.playbackStalledNotification, AVPlayerItem.didPlayToEndTimeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { n in
                let item = n.object as? AVPlayerItem
                let err = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                Editor.rateLog.append("\(name.rawValue) mine=\(item === self.player.currentItem) err=\(err.map { "\($0.domain) \($0.code) \($0.userInfo)" } ?? "-") log=\(item?.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorDomain) \($0.errorComment ?? "")" } ?? [])")
            }
        }
        rateObservation = player.observe(\.rate, options: [.old, .new]) { p, change in
            let frames = Thread.callStackSymbols.dropFirst().dropFirst(7).prefix(8)
                .map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ") }
            Editor.rateLog.append("rate \(change.oldValue ?? -1) -> \(change.newValue ?? -1) at t=\(p.currentTime().seconds) main=\(Thread.isMainThread)\n    " + frames.joined(separator: "\n    "))
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                      queue: .main) { [weak self] t in
            guard let self else { return }
            self.playhead = t
            self.isPlaying = self.player.rate != 0
        }
        loudnessObserver = NotificationCenter.default.addObserver(
            forName: Loudness.updated, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAudioMix() }
    }

    // MARK: - Playback

    func seek(_ t: CMTime) {
        let clamped = max(.zero, min(t, total))
        playhead = clamped
        player.seek(to: clamped, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        if player.rate == 0 {
            if looping, let r = selection, !(playhead >= r.start && playhead < r.end) {
                seek(r.start)
            } else if playhead >= total {
                seek(.zero)
            }
            player.play()
            isPlaying = true
        } else {
            pause()
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    private func applyLoop() {
        player.currentItem?.forwardPlaybackEndTime = (looping ? selection?.end : nil) ?? .invalid
    }

    private func reachedEnd() {
        guard looping else { return }
        seek(selection?.start ?? .zero)
        player.play()
    }

    // MARK: - Selecting (Final Cut style: In and Out set the yellow box's edges)

    func markIn() {
        guard !isEmpty else { return }
        let t = min(playhead, total)
        guard t < total else { return }
        var end = outPoint ?? total
        if end <= t { end = total }
        setRange(t, end)
    }

    func markOut() {
        guard !isEmpty else { return }
        let t = min(playhead, total)
        guard t > .zero else { return }
        var start = inPoint ?? .zero
        if start >= t { start = .zero }
        setRange(start, t)
    }

    func setRange(_ start: CMTime, _ end: CMTime) {
        inPoint = start
        outPoint = end
        applyLoop()
    }

    func clearSelection() {
        inPoint = nil
        outPoint = nil
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    /// Clips the yellow box touches, or the clip under the playhead.
    private var targetClips: [Int] {
        if let r = selection { return Timeline.indices(overlapping: r, in: segments) }
        return Timeline.index(at: playhead, in: segments).map { [$0] } ?? []
    }

    var clipUnderPlayhead: Segment? {
        Timeline.index(at: playhead, in: segments).map { segments[$0] }
    }

    // MARK: - Editing

    func addFiles(_ urls: [URL]) {
        let segs = urls.compactMap(Loader.wholeFile)
        guard !segs.isEmpty else {
            alert = "Flatbed couldn't open those videos."
            return
        }
        insert(segs)
    }

    /// Inserts at the playhead and leaves the playhead at the end, so the
    /// next paste lands straight after. Never replaces the selection.
    func insert(_ clip: [Segment]) {
        guard !clip.isEmpty else { return }
        let at = min(playhead, total)
        let d = Timeline.duration(clip)
        clearSelection()
        apply(Timeline.insert(clip, into: segments, at: at),
              markers: markers.map { $0 > at ? $0 + d : $0 },
              seekTo: at + d)
    }

    func paste(_ clip: TrayClip) { insert(clip.segments) }

    func copy() {
        guard let r = selection else { return }
        addToTray(Timeline.extract(segments, r))
        flash("Copied to the tray")
    }

    func cut() {
        guard let r = selection else { return }
        addToTray(Timeline.extract(segments, r))
        remove(r)
    }

    func delete() {
        guard let r = selection else { return }
        remove(r)
    }

    private func remove(_ r: CMTimeRange) {
        clearSelection()
        let kept = markers.filter { !($0 >= r.start && $0 < r.end) }
            .map { $0 >= r.end ? $0 - r.duration : $0 }
        apply(Timeline.remove(segments, r), markers: kept, seekTo: r.start)
    }

    func trim() {
        guard let r = selection else { return }
        clearSelection()
        let kept = markers.filter { $0 >= r.start && $0 <= r.end }.map { $0 - r.start }
        apply(Timeline.extract(segments, r), markers: kept, seekTo: .zero)
    }

    func removeFromTray(_ clip: TrayClip) {
        tray.removeAll { $0.id == clip.id }
    }

    // MARK: - Per-clip switches

    func toggleFill() {
        let targets = targetClips
        guard !targets.isEmpty else { return }
        var segs = segments
        let fill = !targets.allSatisfy { segs[$0].fill }
        for i in targets { segs[i].fill = fill }
        apply(segs, seekTo: playhead)
        flash(fill ? "Filling the frame" : "Fitting with black bars")
    }

    func toggleClipSound() {
        let targets = targetClips
        guard !targets.isEmpty else { return }
        var segs = segments
        let mute = !targets.allSatisfy { segs[$0].muted }
        for i in targets { segs[i].muted = mute }
        apply(segs, seekTo: playhead)
        flash(mute ? "Clip sound off" : "Clip sound on")
    }

    func toggleAutoLevel() {
        let targets = targetClips
        guard !targets.isEmpty else { return }
        var segs = segments
        let on = !targets.allSatisfy { segs[$0].autoLevel }
        for i in targets { segs[i].autoLevel = on }
        apply(segs, seekTo: playhead)
        flash(on ? "Volume matched" : "Original volume")
    }

    // MARK: - Crop position (drag the picture)

    /// The clip under the playhead, if it's cropped with room to slide.
    var croppableClip: Int? {
        guard renderSize.width > 0, let i = Timeline.index(at: playhead, in: segments) else { return nil }
        let ov = Timeline.cropOverflow(segments[i], renderSize: renderSize)
        return (ov.width > 1 || ov.height > 1) ? i : nil
    }

    private var cropStart: (index: Int, offset: CGPoint)?

    /// `delta` is in output pixels (the view converts from screen points).
    func dragCrop(by delta: CGSize) {
        if cropStart == nil {
            guard let i = croppableClip else { return }
            pause()
            cropStart = (i, segments[i].cropOffset)
        }
        guard let start = cropStart else { return }
        let ov = Timeline.cropOverflow(segments[start.index], renderSize: renderSize)
        var off = start.offset
        if ov.width > 0 { off.x = max(-1, min(1, off.x + delta.width / (ov.width / 2))) }
        if ov.height > 0 { off.y = max(-1, min(1, off.y + delta.height / (ov.height / 2))) }
        var segs = segments
        segs[start.index].cropOffset = off
        player.currentItem?.videoComposition = Timeline.build(segs).videoComposition
        player.seek(to: playhead, toleranceBefore: .zero, toleranceAfter: .zero)
        pendingCrop = off
    }

    private var pendingCrop: CGPoint?

    func endCropDrag() {
        defer { cropStart = nil; pendingCrop = nil }
        guard let start = cropStart, let off = pendingCrop, off != start.offset else { return }
        var segs = segments
        segs[start.index].cropOffset = off
        apply(segs, seekTo: playhead)
    }

    func recentreCrop() {
        guard let i = croppableClip, segments[i].cropOffset != .zero else { return }
        var segs = segments
        segs[i].cropOffset = .zero
        apply(segs, seekTo: playhead)
    }

    // MARK: - Markers

    /// Adds a numbered marker at the playhead, or removes the one it's on.
    func toggleMarker() {
        guard !isEmpty else { return }
        let t = playhead
        pushUndo()
        if let i = markers.firstIndex(where: { abs(($0 - t).seconds) < 0.1 }) {
            markers.remove(at: i)
            flash("Marker removed")
        } else {
            markers = (markers + [t]).sorted()
            flash("Marker \(markers.firstIndex(of: t).map { $0 + 1 } ?? markers.count)")
        }
    }

    func jump(toMarker i: Int) {
        guard markers.indices.contains(i) else { return }
        pause()
        seek(markers[i])
    }

    /// Points a dragged edge or playhead snaps to.
    var snapPoints: [CMTime] { markers + Timeline.boundaries(segments) }

    // MARK: - Music

    func addMusic(_ url: URL) {
        let asset = Loader.asset(url)
        guard !asset.tracks(withMediaType: .audio).isEmpty else {
            alert = "That file has no sound Flatbed can use."
            return
        }
        guard !isEmpty else {
            alert = "Add a video first, then add music under it."
            return
        }
        apply(segments, music: music + [MusicClip(asset: asset, at: min(playhead, total))], seekTo: playhead)
        flash("Added music at \(Self.format(playhead))")
    }

    func removeMusic() {
        guard !music.isEmpty else { return }
        apply(segments, music: [], seekTo: playhead)
    }

    var musicRanges: [CMTimeRange] {
        music.compactMap { m in
            let length = min(m.duration, total - m.at)
            return length > .zero ? CMTimeRange(start: m.at, duration: length) : nil
        }
    }

    // MARK: - Undo

    private func pushUndo() {
        undoStack.append(Snapshot(segments: segments, markers: markers, music: music))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(Snapshot(segments: segments, markers: markers, music: music))
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(segments: segments, markers: markers, music: music))
        restore(next)
    }

    private func restore(_ s: Snapshot) {
        markers = s.markers
        music = s.music
        show(s.segments, seekTo: playhead)
    }

    private func apply(_ new: [Segment], markers newMarkers: [CMTime]? = nil,
                       music newMusic: [MusicClip]? = nil, seekTo t: CMTime) {
        pushUndo()
        if let newMarkers { markers = newMarkers.sorted() }
        if let newMusic { music = newMusic }
        show(new, seekTo: t)
    }

    private func show(_ new: [Segment], seekTo t: CMTime) {
        pause()
        segments = Timeline.normalize(new)
        if let s = selection, s.end > total { clearSelection() }
        markers = markers.filter { $0 <= total }
        let built = Timeline.build(segments, music: music)
        currentBuild = built
        renderSize = built.videoComposition?.renderSize ?? .zero
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        item.audioMix = built.audioMix
        player.replaceCurrentItem(with: item)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in self?.reachedEnd() }
        item.forwardPlaybackEndTime = (looping ? selection?.end : nil) ?? .invalid
        for seg in segments where seg.autoLevel { Loudness.shared.measureIfNeeded(seg.asset) }
        buildID = UUID()
        seek(t)
    }

    /// A loudness measurement finished: update volume matching in place.
    private func refreshAudioMix() {
        guard !isEmpty, let item = player.currentItem else { return }
        let built = Timeline.build(segments, music: music)
        currentBuild = built
        item.audioMix = built.audioMix
    }

    private func addToTray(_ segs: [Segment]) {
        guard let first = segs.first else { return }
        let clip = TrayClip(segments: segs, thumbnail: nil)
        let id = clip.id
        tray.insert(clip, at: 0)

        let generator = AVAssetImageGenerator(asset: first.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 200)
        thumbnailers[id] = generator
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: first.range.start)]) {
            [weak self] _, image, _, _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.thumbnailers[id] = nil
                if let image, let i = self.tray.firstIndex(where: { $0.id == id }) {
                    self.tray[i].thumbnail = UIImage(cgImage: image)
                }
            }
        }
    }

    // MARK: - Messages

    /// A short message over the video that fades by itself.
    func flash(_ message: String) {
        toast = message
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    // MARK: - Frames

    private func grabFrame() -> UIImage? {
        guard let built = currentBuild else { return nil }
        let gen = AVAssetImageGenerator(asset: built.composition)
        gen.videoComposition = built.videoComposition
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        guard let cg = try? gen.copyCGImage(at: playhead, actualTime: nil) else { return nil }
        return UIImage(cgImage: cg)
    }

    func copyFrame() {
        guard let image = grabFrame() else { return }
        UIPasteboard.general.image = image
        flash("Frame copied")
    }

    func saveFrameToPhotos() {
        guard let image = grabFrame() else { return }
        withAddPermission {
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.creationRequestForAsset(from: image)
            }) { ok, error in
                DispatchQueue.main.async {
                    if ok { self.flash("Frame saved to Photos") }
                    else { self.alert = "Couldn't save the frame. \(error?.localizedDescription ?? "")" }
                }
            }
        }
    }

    // MARK: - Saving

    private func withAddPermission(_ then: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async {
                guard status == .authorized || status == .limited else {
                    self.alert = "Flatbed needs permission to add to Photos. You can turn it on in Settings › Privacy & Security › Photos."
                    return
                }
                then()
            }
        }
    }

    func saveToPhotos() {
        guard !isEmpty, saveProgress == nil else { return }
        pause()
        withAddPermission { self.export() }
    }

    private func export() {
        let segs = segments, music = self.music
        saveProgress = 0
        DispatchQueue.global(qos: .userInitiated).async {
            for seg in segs where seg.autoLevel { Loudness.shared.measureNow(seg.asset) }
            let built = Timeline.build(segs, music: music)
            DispatchQueue.main.async { self.runExport(built) }
        }
    }

    private func runExport(_ built: Timeline.Built) {
        guard let session = AVAssetExportSession(asset: built.composition,
                                                 presetName: AVAssetExportPresetHighestQuality) else {
            saveProgress = nil
            alert = "This video couldn't be prepared for saving."
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Flatbed-\(UUID().uuidString).mov")
        session.outputURL = url
        session.outputFileType = .mov
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix

        let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.saveProgress = Double(session.progress)
        }
        session.exportAsynchronously {
            DispatchQueue.main.async {
                timer.invalidate()
                guard session.status == .completed else {
                    self.saveProgress = nil
                    self.alert = "Saving didn't finish. \(session.error?.localizedDescription ?? "")"
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
                }) { ok, error in
                    DispatchQueue.main.async {
                        self.saveProgress = nil
                        if ok { self.flash("Saved to Photos") }
                        else { self.alert = "Couldn't save to Photos. \(error?.localizedDescription ?? "")" }
                    }
                }
            }
        }
    }

    static func format(_ t: CMTime) -> String {
        let secs = t.isNumeric ? max(0, t.seconds) : 0
        let m = Int(secs) / 60
        return String(format: "%d:%05.2f", m, secs - Double(m * 60))
    }
}
