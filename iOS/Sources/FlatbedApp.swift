import AVFoundation
import SwiftUI

@main
struct FlatbedApp: App {
    @StateObject private var editor = Editor()

    var body: some Scene {
        WindowGroup {
            EditorView()
                .environmentObject(editor)
                .onAppear(perform: loadDemoIfAsked)
        }
    }

    /// For automated checks: launched with -demo, load Documents/demo.mp4
    /// twice and set up a selection and markers so the screen shows them.
    private func loadDemoIfAsked() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("demo.mp4")
        // Online simulators (Appetize) pass -demoURL <link to an mp4>.
        if let link = UserDefaults.standard.string(forKey: "demoURL"), let remote = URL(string: link) {
            editor.isImporting = true
            URLSession.shared.downloadTask(with: remote) { tmp, _, _ in
                if let tmp {
                    try? FileManager.default.removeItem(at: url)
                    try? FileManager.default.moveItem(at: tmp, to: url)
                }
                DispatchQueue.main.async {
                    editor.isImporting = false
                    runDemo(url, docs: docs)
                }
            }.resume()
            return
        }
        guard ProcessInfo.processInfo.arguments.contains("-demo") else { return }
        // Test builds for online simulators carry a demo video inside the app.
        if !FileManager.default.fileExists(atPath: url.path),
           let bundled = Bundle.main.url(forResource: "demo", withExtension: "mp4") {
            runDemo(bundled, docs: docs)
            return
        }
        runDemo(url, docs: docs)
    }

    private func runDemo(_ url: URL, docs: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            editor.alert = "Demo video didn't download."
            return
        }
        editor.addFiles([url, url])
        func at(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        editor.seek(at(3)); editor.toggleMarker()
        editor.seek(at(14)); editor.toggleMarker()
        editor.setRange(at(5), at(12))
        editor.seek(at(7))
        // Diagnostics for automated checks: does the edited video play, and
        // does the same file play on its own?
        editor.player.play()
        let plain = AVPlayer(url: url)
        plain.isMuted = true
        plain.play()
        // Same edit, played without the frame layout, and with a fresh item.
        let built = Timeline.build(editor.segments)
        let noLayout = AVPlayer(playerItem: AVPlayerItem(asset: built.composition))
        noLayout.isMuted = true
        noLayout.play()
        let freshItem = AVPlayerItem(asset: built.composition)
        freshItem.videoComposition = built.videoComposition
        let fresh = AVPlayer(playerItem: freshItem)
        fresh.isMuted = true
        fresh.play()
        final class Validator: NSObject, AVVideoCompositionValidationHandling {
            var problems: [String] = []
            func videoComposition(_ vc: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidValueForKey key: String) -> Bool { problems.append("invalid \(key)"); return true }
            func videoComposition(_ vc: AVVideoComposition, shouldContinueValidatingAfterFindingEmptyTimeRange timeRange: CMTimeRange) -> Bool { problems.append("empty \(timeRange.start.seconds)-\(timeRange.end.seconds)"); return true }
            func videoComposition(_ vc: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidTimeRangeIn instruction: AVVideoCompositionInstructionProtocol) -> Bool { problems.append("bad range \(instruction.timeRange.start.seconds)-\(instruction.timeRange.end.seconds)"); return true }
            func videoComposition(_ vc: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidTrackIDIn instruction: AVVideoCompositionInstructionProtocol, layerInstruction: AVVideoCompositionLayerInstruction, asset: AVAsset) -> Bool { problems.append("bad track \(layerInstruction.trackID)"); return true }
        }
        let validator = Validator()
        let valid = built.videoComposition?.isValid(for: built.composition,
                                                    timeRange: CMTimeRange(start: .zero, duration: built.composition.duration),
                                                    validationDelegate: validator) ?? true
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            let p = editor.player
            let item = p.currentItem
            let layer = PlayerLayerView.lastLayer
            let report = [
                "edited: time=\(p.currentTime().seconds) rate=\(p.rate) control=\(p.timeControlStatus.rawValue) waiting=\(p.reasonForWaitingToPlay?.rawValue ?? "-")",
                "edited: itemStatus=\(item?.status.rawValue ?? -1) error=\(String(describing: item?.error)) log=\(item?.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? [])",
                "edited: layerReady=\(layer?.isReadyForDisplay ?? false) videoRect=\(layer?.videoRect ?? .zero)",
                "edited: hasVideoComposition=\(item?.videoComposition != nil) hasAudioMix=\(item?.audioMix != nil) tracks=\(item?.asset.tracks.map { "\($0.mediaType.rawValue)#\($0.trackID)" } ?? [])",
                "noLayout: time=\(noLayout.currentTime().seconds) control=\(noLayout.timeControlStatus.rawValue)",
                "fresh: time=\(fresh.currentTime().seconds) control=\(fresh.timeControlStatus.rawValue) error=\(String(describing: freshItem.error))",
                "validation: valid=\(valid) problems=\(validator.problems) compDuration=\(built.composition.duration.seconds) instr=\(built.videoComposition?.instructions.map { "\($0.timeRange.start.seconds)-\($0.timeRange.end.seconds)" } ?? []) render=\(built.videoComposition?.renderSize ?? .zero) frame=\(built.videoComposition?.frameDuration.seconds ?? 0)",
                "plain: time=\(plain.currentTime().seconds) rate=\(plain.rate) control=\(plain.timeControlStatus.rawValue) waiting=\(plain.reasonForWaitingToPlay?.rawValue ?? "-") status=\(plain.currentItem?.status.rawValue ?? -1)",
            ].joined(separator: "\n")
            plain.pause()
            noLayout.pause(); fresh.pause()
            try? report.write(to: docs.appendingPathComponent("demo-report.txt"), atomically: true, encoding: .utf8)
        }
    }
}
