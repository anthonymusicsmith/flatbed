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

/// The iPhone/iPad editor. Same engine as the Mac app (Timeline.swift):
/// the video is a list of pieces of source files, so editing is instant
/// and nothing is re-encoded until you save to Photos.
final class Editor: ObservableObject {
    @Published private(set) var segments: [Segment] = []
    @Published private(set) var playhead: CMTime = .zero
    @Published private(set) var isPlaying = false
    @Published var inPoint: CMTime?
    @Published var outPoint: CMTime?
    @Published var tray: [TrayClip] = []
    @Published private(set) var saveProgress: Double?
    @Published var isImporting = false
    @Published var alert: String?

    let player = AVPlayer()
    private var undoStack: [[Segment]] = []
    private var redoStack: [[Segment]] = []
    private var timeObserver: Any?
    private var thumbnailers: [UUID: AVAssetImageGenerator] = [:]

    var total: CMTime { Timeline.duration(segments) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isEmpty: Bool { segments.isEmpty }

    var selection: CMTimeRange? {
        guard let i = inPoint, let o = outPoint, o > i else { return nil }
        return CMTimeRange(start: i, end: o)
    }

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                      queue: .main) { [weak self] t in
            guard let self else { return }
            self.playhead = t
            self.isPlaying = self.player.rate != 0
        }
    }

    // MARK: - Playback

    func seek(_ t: CMTime) {
        let clamped = max(.zero, min(t, total))
        playhead = clamped
        player.seek(to: clamped, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        if player.rate == 0 {
            if playhead >= total { seek(.zero) }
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

    // MARK: - Selecting

    func markIn() {
        guard !isEmpty else { return }
        inPoint = playhead
        if let o = outPoint, o <= playhead { outPoint = nil }
    }

    func markOut() {
        guard !isEmpty else { return }
        let i = inPoint ?? .zero
        guard playhead > i else { return }
        inPoint = i
        outPoint = playhead
    }

    func clearSelection() {
        inPoint = nil
        outPoint = nil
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

    /// Inserts at the playhead (or over the selection) and leaves the
    /// playhead at the end, so the next paste lands straight after.
    func insert(_ clip: [Segment]) {
        guard !clip.isEmpty else { return }
        var segs = segments
        var at = min(playhead, total)
        if let r = selection {
            segs = Timeline.remove(segs, r)
            at = r.start
        }
        apply(Timeline.insert(clip, into: segs, at: at), seekTo: at + Timeline.duration(clip))
    }

    func paste(_ clip: TrayClip) { insert(clip.segments) }

    func copy() {
        guard let r = selection else { return }
        addToTray(Timeline.extract(segments, r))
    }

    func cut() {
        guard let r = selection else { return }
        addToTray(Timeline.extract(segments, r))
        apply(Timeline.remove(segments, r), seekTo: r.start)
    }

    func delete() {
        guard let r = selection else { return }
        apply(Timeline.remove(segments, r), seekTo: r.start)
    }

    func trim() {
        guard let r = selection else { return }
        apply(Timeline.extract(segments, r), seekTo: .zero)
    }

    func removeFromTray(_ clip: TrayClip) {
        tray.removeAll { $0.id == clip.id }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(segments)
        show(previous, seekTo: playhead)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(segments)
        show(next, seekTo: playhead)
    }

    private func apply(_ new: [Segment], seekTo t: CMTime) {
        undoStack.append(segments)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        show(new, seekTo: t)
    }

    private func show(_ new: [Segment], seekTo t: CMTime) {
        pause()
        segments = Timeline.normalize(new)
        clearSelection()
        let built = Timeline.build(segments)
        let item = AVPlayerItem(asset: built.composition)
        item.videoComposition = built.videoComposition
        player.replaceCurrentItem(with: item)
        seek(t)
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

    // MARK: - Saving

    func saveToPhotos() {
        guard !isEmpty, saveProgress == nil else { return }
        pause()
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async {
                guard status == .authorized || status == .limited else {
                    self.alert = "Flatbed needs permission to add videos to Photos. You can turn it on in Settings › Privacy & Security › Photos."
                    return
                }
                self.export()
            }
        }
    }

    private func export() {
        let built = Timeline.build(segments)
        guard let session = AVAssetExportSession(asset: built.composition,
                                                 presetName: AVAssetExportPresetHighestQuality) else {
            alert = "This video couldn't be prepared for saving."
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Flatbed-\(UUID().uuidString).mov")
        session.outputURL = url
        session.outputFileType = .mov
        session.videoComposition = built.videoComposition

        saveProgress = 0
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
                        self.alert = ok ? "Saved to Photos."
                                        : "Couldn't save to Photos. \(error?.localizedDescription ?? "")"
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
