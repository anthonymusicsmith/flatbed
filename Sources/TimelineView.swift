import AppKit
import AVFoundation

/// The strip under the video: a filmstrip of frames, thin lines where clips
/// join, the yellow In/Out range and the red playhead.
///
/// - Click or drag anywhere to move the playhead (the range stays put).
/// - Drag a yellow edge to move the In or Out point.
/// - Hold ⌥ (Option) and drag to draw a new range.
/// - Numbered blue markers (M). Dragging snaps to markers and clip joins.
final class TimelineView: NSView {
    var markers: [CMTime] = [] { didSet { needsDisplay = true } }
    /// Where music / voiceover plays, drawn as a green bar along the bottom.
    var musicRanges: [CMTimeRange] = [] { didSet { needsDisplay = true } }
    var duration: CMTime = .zero { didSet { needsDisplay = true } }
    var boundaries: [CMTime] = [] { didSet { needsDisplay = true } }
    var playhead: CMTime = .zero { didSet { needsDisplay = true } }
    var selection: CMTimeRange? {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    var onSeek: ((CMTime) -> Void)?
    var onSelect: ((CMTimeRange?) -> Void)?
    /// Double-click: select the whole clip at this time.
    var onSelectClip: ((CMTime) -> Void)?

    private let inset: CGFloat = 12
    private let edgeGrab: CGFloat = 10
    private let snapDistance: CGFloat = 8

    /// Pulls a time onto a nearby marker or clip join (within a few pixels).
    private func snapped(_ t: CMTime) -> CMTime {
        let x = xPos(for: t)
        var best: (CMTime, CGFloat)?
        for c in markers + boundaries {
            let d = abs(xPos(for: c) - x)
            if d <= snapDistance, d < (best?.1 ?? .infinity) { best = (c, d) }
        }
        return best?.0 ?? t
    }

    private enum Drag { case scrub, edge(isStart: Bool), newRange(anchor: CMTime) }
    private var drag: Drag?

    // Filmstrip
    private var asset: AVAsset?
    private var videoComposition: AVVideoComposition?
    private var generator: AVAssetImageGenerator?
    private var thumbs: [Int: CGImage] = [:]
    private var thumbTimes: [CMTime] = []
    private var thumbWidth: CGFloat = 0
    private var generation = 0
    private var pendingRefresh = false

    override var isFlipped: Bool { true }
    private var hasLength: Bool { duration.isNumeric && duration.seconds > 0 }
    private var track: NSRect { bounds.insetBy(dx: inset, dy: 10) }

    // MARK: - Geometry

    private func xPos(for t: CMTime) -> CGFloat {
        guard hasLength else { return track.minX }
        let f = max(0, min(1, t.seconds / duration.seconds))
        return track.minX + CGFloat(f) * track.width
    }

    private func time(at x: CGFloat) -> CMTime {
        guard hasLength, track.width > 0 else { return .zero }
        let f = max(0, min(1, Double((x - track.minX) / track.width)))
        return CMTime(seconds: f * duration.seconds, preferredTimescale: 600)
    }

    // MARK: - Filmstrip

    func setVideo(_ asset: AVAsset, videoComposition: AVVideoComposition?) {
        self.asset = asset
        self.videoComposition = videoComposition
        scheduleThumbnailRefresh()
    }

    /// Width the current filmstrip was laid out for. Whenever the real width
    /// differs (first layout, window resize), the frames are fetched again.
    private var filmstripWidth: CGFloat = -1

    override func layout() {
        super.layout()
        refreshIfWidthChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshIfWidthChanged()
    }

    private func refreshIfWidthChanged() {
        if asset != nil, abs(track.width - filmstripWidth) > 1 { scheduleThumbnailRefresh() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scheduleThumbnailRefresh()
    }

    /// Coalesces bursts of resizes and edits into one refresh.
    private func scheduleThumbnailRefresh() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.pendingRefresh = false
            self?.refreshThumbnails()
        }
    }

    private func refreshThumbnails() {
        generator?.cancelAllCGImageGeneration()
        generator = nil
        generation += 1
        thumbs = [:]
        thumbTimes = []
        needsDisplay = true

        guard let asset, let videoComposition, hasLength, track.width > 20 else { return }
        filmstripWidth = track.width
        let size = videoComposition.renderSize
        let aspect = size.height > 0 ? size.width / size.height : 16.0 / 9.0
        let h = track.height
        let count = max(1, Int(ceil(track.width / max(24, h * aspect))))
        thumbWidth = track.width / CGFloat(count)

        let total = duration.seconds
        thumbTimes = (0..<count).map { i in
            CMTime(seconds: (Double(i) + 0.5) / Double(count) * total, preferredTimescale: 600)
        }

        let gen = AVAssetImageGenerator(asset: asset)
        gen.videoComposition = videoComposition
        gen.appliesPreferredTrackTransform = true
        let scale = window?.backingScaleFactor ?? 2
        gen.maximumSize = CGSize(width: thumbWidth * scale, height: h * scale)
        let slack = CMTime(seconds: max(0.05, total / Double(count) / 2), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = slack
        gen.requestedTimeToleranceAfter = slack
        generator = gen

        let myGeneration = generation
        let times = thumbTimes
        gen.generateCGImagesAsynchronously(forTimes: times.map { NSValue(time: $0) }) {
            [weak self] requested, image, _, result, _ in
            guard result == .succeeded, let image else { return }
            DispatchQueue.main.async {
                guard let self, self.generation == myGeneration,
                      let i = times.firstIndex(where: { $0 == requested }) else { return }
                self.thumbs[i] = image
                self.needsDisplay = true
            }
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let track = self.track
        let trackPath = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
        NSColor.black.withAlphaComponent(0.35).setFill()
        trackPath.fill()
        guard hasLength else { return }
        refreshIfWidthChanged()

        // Filmstrip, clipped to the rounded track.
        NSGraphicsContext.saveGraphicsState()
        trackPath.addClip()
        if let ctx = NSGraphicsContext.current?.cgContext, !thumbTimes.isEmpty {
            for i in 0..<thumbTimes.count {
                let r = NSRect(x: track.minX + CGFloat(i) * thumbWidth, y: track.minY,
                               width: thumbWidth, height: track.height)
                if let img = thumbs[i] {
                    // Flipped view: draw the image upright.
                    ctx.saveGState()
                    ctx.translateBy(x: r.minX, y: r.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(img, in: aspectFill(CGSize(width: img.width, height: img.height),
                                                 into: CGRect(origin: .zero, size: r.size)))
                    ctx.restoreGState()
                } else {
                    NSColor.darkGray.withAlphaComponent(0.6).setFill()
                    r.insetBy(dx: 0.5, dy: 0).fill()
                }
            }
        } else {
            NSColor.systemBlue.withAlphaComponent(0.5).setFill()
            track.fill()
        }

        // Where clips join.
        if boundaries.count > 2 {
            for t in boundaries.dropFirst().dropLast() {
                let x = xPos(for: t)
                NSColor.black.setFill()
                NSRect(x: x - 1.5, y: track.minY, width: 3, height: track.height).fill()
                NSColor.white.withAlphaComponent(0.9).setFill()
                NSRect(x: x - 0.5, y: track.minY, width: 1, height: track.height).fill()
            }
        }

        // Dim everything outside the range so the selection pops.
        if let s = selection {
            let x0 = xPos(for: s.start), x1 = xPos(for: s.end)
            NSColor.black.withAlphaComponent(0.45).setFill()
            NSRect(x: track.minX, y: track.minY, width: max(0, x0 - track.minX), height: track.height).fill()
            NSRect(x: x1, y: track.minY, width: max(0, track.maxX - x1), height: track.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // The yellow box, with chunky grab handles on each edge.
        if let s = selection {
            let x0 = xPos(for: s.start), x1 = max(xPos(for: s.end), x0 + 2)
            let box = NSRect(x: x0, y: track.minY - 4, width: x1 - x0, height: track.height + 8)
            let yellow = NSColor.systemYellow
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
            path.lineWidth = 3
            yellow.setStroke()
            path.stroke()
            yellow.setFill()
            for x in [x0, x1 - 6] {
                NSBezierPath(roundedRect: NSRect(x: x, y: box.minY, width: 6, height: box.height),
                             xRadius: 2, yRadius: 2).fill()
            }
            // Little grip lines on the handles.
            NSColor.black.withAlphaComponent(0.5).setFill()
            for x in [x0 + 2.5, x1 - 3.5] {
                NSRect(x: x, y: box.midY - 6, width: 1, height: 12).fill()
            }
        }

        // Music / voiceover.
        for r in musicRanges {
            let x0 = xPos(for: r.start), x1 = xPos(for: r.end)
            let bar = NSRect(x: x0, y: track.maxY - 7, width: max(2, x1 - x0), height: 5)
            NSColor.systemGreen.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        }

        // Markers: a blue line with its number in a little tab.
        let numberAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        for (i, m) in markers.enumerated() where m <= duration {
            let x = xPos(for: m)
            NSColor.systemBlue.setFill()
            NSRect(x: x - 1, y: track.minY, width: 2, height: track.height).fill()
            let label = NSAttributedString(string: "\(i + 1)", attributes: numberAttrs)
            let w = max(13, label.size().width + 6)
            let tab = NSRect(x: x - 1, y: track.minY + 1, width: w, height: 13)
            NSBezierPath(roundedRect: tab, xRadius: 3, yRadius: 3).fill()
            label.draw(at: NSPoint(x: tab.minX + (w - label.size().width) / 2, y: tab.minY + 1))
        }

        // Playhead.
        let px = xPos(for: playhead)
        NSColor.systemRed.setFill()
        NSRect(x: px - 1, y: 1, width: 2, height: bounds.height - 2).fill()
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: px - 5, y: 1))
        tri.line(to: NSPoint(x: px + 5, y: 1))
        tri.line(to: NSPoint(x: px, y: 7))
        tri.close()
        tri.fill()
    }

    private func aspectFill(_ image: CGSize, into r: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0 else { return r }
        let s = max(r.width / image.width, r.height / image.height)
        let w = image.width * s, h = image.height * s
        return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    // MARK: - VoiceOver: a slider that moves one second at a time

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Timeline" }

    override func accessibilityValue() -> Any? {
        func say(_ t: CMTime) -> String { String(format: "%.1f seconds", t.isNumeric ? t.seconds : 0) }
        var v = "\(say(playhead)) of \(say(duration))"
        if let s = selection { v += ", selected from \(say(s.start)) to \(say(s.end))" }
        return v
    }

    override func accessibilityPerformIncrement() -> Bool { nudge(1) }
    override func accessibilityPerformDecrement() -> Bool { nudge(-1) }

    private func nudge(_ seconds: Double) -> Bool {
        guard hasLength else { return false }
        onSeek?(max(.zero, min(duration, playhead + CMTime(seconds: seconds, preferredTimescale: 600))))
        return true
    }

    // MARK: - Mouse

    override func resetCursorRects() {
        guard let s = selection, hasLength else { return }
        for x in [xPos(for: s.start), xPos(for: s.end)] {
            addCursorRect(NSRect(x: x - edgeGrab, y: 0, width: edgeGrab * 2, height: bounds.height),
                          cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard hasLength else { return }
        let x = convert(event.locationInWindow, from: nil).x
        if event.clickCount == 2 {
            onSelectClip?(time(at: x))
            return
        }
        let t = snapped(time(at: x))

        if let s = selection {
            let d0 = abs(x - xPos(for: s.start)), d1 = abs(x - xPos(for: s.end))
            if min(d0, d1) <= edgeGrab {
                drag = .edge(isStart: d0 <= d1)
                return
            }
        }
        if event.modifierFlags.contains(.option) {
            drag = .newRange(anchor: t)
        } else {
            drag = .scrub
        }
        onSeek?(t)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, hasLength else { return }
        let t = snapped(time(at: convert(event.locationInWindow, from: nil).x))
        let minLength = CMTime(value: 1, timescale: 30)

        switch drag {
        case .scrub:
            onSeek?(t)
        case .newRange(let anchor):
            let a = min(anchor, t), b = max(anchor, t)
            onSelect?(b > a ? CMTimeRange(start: a, end: b) : nil)
            onSeek?(t)
        case .edge(let isStart):
            guard let s = selection else { return }
            if isStart {
                let start = max(.zero, min(t, s.end - minLength))
                onSelect?(CMTimeRange(start: start, end: s.end))
                onSeek?(start)
            } else {
                let end = min(duration, max(t, s.start + minLength))
                onSelect?(CMTimeRange(start: s.start, end: end))
                onSeek?(end)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        window?.invalidateCursorRects(for: self)
    }
}
