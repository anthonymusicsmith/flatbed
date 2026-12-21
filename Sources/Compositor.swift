#if os(iOS)
import AVFoundation
import CoreImage

/// Draws each output frame with Core Image into a plain 32-bit BGRA buffer.
///
/// On iPhone, AVFoundation's built-in renderer can hand the screen layer
/// frames in a pixel format it rejects ("CoreAnimation image queue does not
/// support this pixel format"), leaving the preview black and stopping
/// playback. BGRA is accepted everywhere. Same transforms and crops as the
/// built-in renderer: they come from the layer instructions in Timeline.swift.
final class BGRACompositor: NSObject, AVVideoCompositing {
    private static let bgra: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]

    var sourcePixelBufferAttributes: [String: Any]? { Self.bgra }
    var requiredPixelBufferAttributesForRenderContext: [String: Any] { Self.bgra }

    private let context = CIContext(options: [.cacheIntermediates: false])
    private var renderSize: CGSize = .zero

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderSize = newRenderContext.size
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let out = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "Flatbed", code: 2))
            return
        }
        let size = request.renderContext.size
        let frame = CGRect(origin: .zero, size: size)
        var image = CIImage(color: .black).cropped(to: frame)

        if let instruction = request.videoCompositionInstruction as? AVVideoCompositionInstruction {
            // Draw bottom layer first.
            for layer in instruction.layerInstructions.reversed() {
                guard let source = request.sourceFrame(byTrackID: layer.trackID) else { continue }
                var transform = CGAffineTransform.identity
                var endTransform = CGAffineTransform.identity
                var range = CMTimeRange.zero
                _ = layer.getTransformRamp(for: request.compositionTime, start: &transform,
                                           end: &endTransform, timeRange: &range)
                let srcHeight = CGFloat(CVPixelBufferGetHeight(source))
                // AVFoundation transforms use a top-left origin; Core Image a
                // bottom-left one. Flip in, transform, flip out.
                let flipIn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: srcHeight)
                let flipOut = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
                let placed = CIImage(cvPixelBuffer: source)
                    .transformed(by: flipIn.concatenating(transform).concatenating(flipOut))
                    .cropped(to: frame)
                image = placed.composited(over: image)
            }
        }

        context.render(image, to: out, bounds: frame, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        request.finish(withComposedVideoFrame: out)
    }

    func cancelAllPendingVideoCompositionRequests() {}
}
#endif
