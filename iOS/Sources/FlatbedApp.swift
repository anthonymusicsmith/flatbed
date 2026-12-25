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
        .commands { EditorCommands(editor: editor) }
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
            editor.alert = Notice(title: "Demo Video Didn't Download")
            return
        }
        editor.addFiles([url, url])
        func at(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        editor.seek(at(3)); editor.toggleMarker()
        editor.seek(at(14)); editor.toggleMarker()
        editor.setRange(at(5), at(12))
        editor.seek(at(7))
        // Diagnostics for automated checks: does the edited video play and draw?
        editor.player.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            let p = editor.player
            let layer = PlayerLayerView.lastLayer
            let report = "edited: time=\(p.currentTime().seconds) control=\(p.timeControlStatus.rawValue) layerReady=\(layer?.isReadyForDisplay ?? false)"
            editor.pause()
            try? report.write(to: docs.appendingPathComponent("demo-report.txt"), atomically: true, encoding: .utf8)
        }
    }
}
