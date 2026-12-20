// Draws the timeline strip for a real video into timeline.png, off screen,
// so CI can check the filmstrip and yellow range actually render.
// Usage: render-timeline <video> <out.png> [portrait-video]
import AppKit
import AVFoundation

_ = NSApplication.shared
let args = CommandLine.arguments
guard args.count >= 3, let seg = Loader.wholeFile(URL(fileURLWithPath: args[1])) else {
    print("could not open video"); exit(1)
}
// Landscape clip, then a portrait clip fitted (black bars), then the same
// portrait clip filled (cropped).
var segs = [seg, seg]
if args.count >= 4, let p = Loader.wholeFile(URL(fileURLWithPath: args[3])) {
    var fitted = p
    fitted.fill = false
    var filled = p
    filled.fill = true
    segs = [seg, fitted, filled]
}
let built = Timeline.build(segs)

// Start at zero size like a real window does, then get laid out.
let view = TimelineView(frame: .zero)
view.duration = Timeline.duration(segs)
view.boundaries = Timeline.boundaries(segs)
view.setVideo(built.composition, videoComposition: built.videoComposition)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 76),
                      styleMask: [.borderless], backing: .buffered, defer: false)
let container = NSView(frame: window.contentLayoutRect)
window.contentView = container
view.translatesAutoresizingMaskIntoConstraints = false
container.addSubview(view)
NSLayoutConstraint.activate([
    view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
    view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    view.topAnchor.constraint(equalTo: container.topAnchor),
    view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
])
container.layoutSubtreeIfNeeded()
view.selection = CMTimeRange(start: CMTime(seconds: 4, preferredTimescale: 600),
                             end: CMTime(seconds: 16, preferredTimescale: 600))
view.playhead = CMTime(seconds: 7, preferredTimescale: 600)
view.markers = [2, 12, 25].map { CMTime(seconds: $0, preferredTimescale: 600) }
view.musicRanges = [CMTimeRange(start: CMTime(seconds: 10, preferredTimescale: 600), duration: CMTime(seconds: 14, preferredTimescale: 600))]

RunLoop.main.run(until: Date().addingTimeInterval(5))
container.layoutSubtreeIfNeeded()

guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("no bitmap"); exit(1) }
view.cacheDisplay(in: view.bounds, to: rep)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
print("rendered \(Int(view.bounds.width))x\(Int(view.bounds.height))")
