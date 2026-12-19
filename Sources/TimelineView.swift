import AppKit
import AVFoundation

/// The thin strip under the video: one coloured block per clip, the
/// selection, the in/out marks and the playhead. Click to jump, drag to select.
final class TimelineView: NSView {
    var duration: CMTime = .zero { didSet { needsDisplay = true } }
    var boundaries: [CMTime] = [] { didSet { needsDisplay = true } }
    var playhead: CMTime = .zero { didSet { needsDisplay = true } }
    var selection: CMTimeRange? { didSet { needsDisplay = true } }
    var inPoint: CMTime? { didSet { needsDisplay = true } }
    var outPoint: CMTime? { didSet { needsDisplay = true } }

    var onSeek: ((CMTime) -> Void)?
    var onSelect: ((CMTimeRange?) -> Void)?

    private let inset: CGFloat = 12
    private var dragStart: CMTime?
    private var dragged = false

    override var isFlipped: Bool { true }

    private var hasLength: Bool { duration.isNumeric && duration.seconds > 0 }

    private func xPos(for t: CMTime) -> CGFloat {
        guard hasLength else { return inset }
        let f = max(0, min(1, t.seconds / duration.seconds))
        return inset + CGFloat(f) * (bounds.width - 2 * inset)
    }

    private func time(at x: CGFloat) -> CMTime {
        guard hasLength, bounds.width > 2 * inset else { return .zero }
        let f = max(0, min(1, Double((x - inset) / (bounds.width - 2 * inset))))
        return CMTime(seconds: f * duration.seconds, preferredTimescale: 600)
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: inset, dy: 12)
        NSColor.black.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        guard hasLength else { return }

        let colours = [NSColor.systemBlue.withAlphaComponent(0.6),
                       NSColor.systemTeal.withAlphaComponent(0.6)]
        if boundaries.count > 1 {
            for i in 0..<(boundaries.count - 1) {
                let x0 = xPos(for: boundaries[i]), x1 = xPos(for: boundaries[i + 1])
                colours[i % 2].setFill()
                NSRect(x: x0, y: track.minY, width: max(1, x1 - x0), height: track.height).fill()
            }
        }

        if let s = selection {
            let r = NSRect(x: xPos(for: s.start), y: 4,
                           width: max(1, xPos(for: s.end) - xPos(for: s.start)), height: bounds.height - 8)
            NSColor.controlAccentColor.withAlphaComponent(0.35).setFill()
            r.fill()
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: r).stroke()
        }

        NSColor.systemYellow.setFill()
        for t in [inPoint, outPoint].compactMap({ $0 }) {
            NSRect(x: xPos(for: t) - 1, y: 4, width: 2, height: bounds.height - 8).fill()
        }

        NSColor.systemRed.setFill()
        NSRect(x: xPos(for: playhead) - 1, y: 2, width: 2, height: bounds.height - 4).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let t = time(at: convert(event.locationInWindow, from: nil).x)
        dragStart = t
        dragged = false
        onSeek?(t)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let t = time(at: convert(event.locationInWindow, from: nil).x)
        dragged = true
        let a = min(start, t), b = max(start, t)
        onSelect?(b > a ? CMTimeRange(start: a, end: b) : nil)
        onSeek?(t)
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged { onSelect?(nil) }
        dragStart = nil
    }
}
