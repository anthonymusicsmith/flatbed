import AppKit
import AVFoundation

/// A video window's contents. Behaves like a text document:
/// ⌘S writes the edit straight back to the file, Save As picks a new
/// name and format. No projects, no libraries, no export dialog.
@objc(VideoDocument)
final class VideoDocument: NSDocument {
    private(set) var segments: [Segment] = []
    private var snapshotForSave: [Segment] = []
    private var markersForSave: [CMTime] = []
    private var musicForSave: [MusicClip] = []

    var onChange: (() -> Void)?
    var onSaveProgress: ((Float?) -> Void)?

    override class var autosavesInPlace: Bool { false }
    override class var preservesVersions: Bool { false }

    override func makeWindowControllers() {
        addWindowController(EditorWindowController(document: self))
    }

    override func read(from url: URL, ofType typeName: String) throws {
        guard let whole = Loader.wholeFile(url) else {
            throw Self.error("Flatbed can't open “\(url.lastPathComponent)”. It may be a format macOS can't play.")
        }
        segments = [whole]
        markers = MarkerStore.load(url)
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        undoManager?.removeAllActions()
        onChange?()
    }

    /// Every edit goes through here so it can be undone. Markers ride along
    /// so they move with the video when you cut or paste.
    func apply(_ new: [Segment], markers newMarkers: [CMTime]? = nil,
               music newMusic: [MusicClip]? = nil, actionName: String) {
        let old = segments, oldMarkers = markers, oldMusic = music
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.apply(old, markers: oldMarkers, music: oldMusic, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        segments = Timeline.normalize(new)
        if let newMarkers { markers = newMarkers.sorted() }
        if let newMusic { music = newMusic }
        onChange?()
    }

    // MARK: - Markers (numbered by position; not written into the video file)

    private(set) var markers: [CMTime] = []

    /// Music / voiceover laid under the video. Baked into the file on save.
    private(set) var music: [MusicClip] = []

    func setMusic(_ new: [MusicClip], actionName: String) {
        let old = music
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.setMusic(old, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        music = new
        onChange?()
    }
    var onMarkersChange: (() -> Void)?

    /// Changes only the markers, without reloading the video, so pressing M
    /// while playing doesn't interrupt playback.
    func setMarkers(_ new: [CMTime], actionName: String) {
        let old = markers
        undoManager?.registerUndo(withTarget: self) { doc in
            doc.setMarkers(old, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        markers = new.sorted()
        onMarkersChange?()
    }

    // MARK: - Saving

    override func canAsynchronouslyWrite(to url: URL, ofType typeName: String,
                                         for saveOperation: NSDocument.SaveOperationType) -> Bool { true }

    override func save(to url: URL, ofType typeName: String,
                       for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        snapshotForSave = segments
        markersForSave = markers
        musicForSave = music
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            if error == nil, saveOperation != .saveToOperation {
                DispatchQueue.main.async { self?.reloadAfterSave(url) }
            }
            completionHandler(error)
        }
    }

    override func writeSafely(to url: URL, ofType typeName: String,
                              for saveOperation: NSDocument.SaveOperationType) throws {
        let segs = snapshotForSave
        guard !segs.isEmpty else {
            throw Self.error("There's nothing to save yet. Paste or drop some video in first.")
        }
        unblockUserInteraction()
        let markers = markersForSave

        // Only markers changed? Then don't re-encode, just store them.
        if saveOperation == .saveOperation, segs.count == 1, musicForSave.isEmpty,
           !segs[0].muted,
           let source = segs[0].asset as? AVURLAsset,
           source.url.standardizedFileURL == url.standardizedFileURL,
           segs[0].range.start == .zero, segs[0].range.duration == source.duration {
            MarkerStore.save(markers, to: url)
            return
        }

        for seg in segs where seg.autoLevel { Loudness.shared.measureNow(seg.asset) }
        let built = Timeline.build(segs, music: musicForSave)
        guard let session = AVAssetExportSession(asset: built.composition,
                                                 presetName: AVAssetExportPresetHighestQuality) else {
            throw Self.error("macOS couldn't set up the save for this video.")
        }
        let wanted = AVFileType(rawValue: typeName)
        let fileType: AVFileType = session.supportedFileTypes.contains(wanted) ? wanted : .mov

        // Write next to the destination first, then swap it in, so the
        // original is never half-overwritten if something goes wrong.
        let fm = FileManager.default
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let tmp = url.deletingLastPathComponent().appendingPathComponent(
            ".\(url.deletingPathExtension().lastPathComponent)-flatbed-\(UUID().uuidString).\(ext)")

        session.outputURL = tmp
        session.outputFileType = fileType
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix

        let done = DispatchSemaphore(value: 0)
        session.exportAsynchronously { done.signal() }
        while done.wait(timeout: .now() + 0.2) == .timedOut {
            let p = session.progress
            DispatchQueue.main.async { self.onSaveProgress?(p) }
        }
        DispatchQueue.main.async { self.onSaveProgress?(nil) }

        guard session.status == .completed else {
            try? fm.removeItem(at: tmp)
            throw session.error ?? Self.error("Saving didn't finish.")
        }
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
        MarkerStore.save(markers, to: url)
    }

    /// After a save the window shows the file that's now on disk.
    private func reloadAfterSave(_ url: URL) {
        guard let whole = Loader.wholeFile(url) else { return }
        segments = [whole]
        music = []
        undoManager?.removeAllActions()
        onChange?()
    }

    static func error(_ message: String) -> NSError {
        NSError(domain: "Flatbed", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Markers are kept with the video file as a hidden file attribute, so they
/// come back when you reopen it on this Mac without changing the video.
enum MarkerStore {
    private static let name = "org.flatbed.markers"

    static func load(_ url: URL) -> [CMTime] {
        let len = getxattr(url.path, name, nil, 0, 0, 0)
        guard len > 0 else { return [] }
        var data = Data(count: len)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, len, 0, 0) }
        guard read == len, let secs = try? JSONDecoder().decode([Double].self, from: data) else { return [] }
        return secs.map { CMTime(seconds: $0, preferredTimescale: 600) }.sorted()
    }

    static func save(_ markers: [CMTime], to url: URL) {
        if markers.isEmpty {
            removexattr(url.path, name, 0)
            return
        }
        guard let data = try? JSONEncoder().encode(markers.map { $0.seconds }) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, data.count, 0, 0) }
    }
}
