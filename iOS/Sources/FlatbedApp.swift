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
        guard ProcessInfo.processInfo.arguments.contains("-demo") else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("demo.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        editor.addFiles([url, url])
        func at(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        editor.seek(at(3)); editor.toggleMarker()
        editor.seek(at(14)); editor.toggleMarker()
        editor.setRange(at(5), at(12))
        editor.seek(at(7))
    }
}
