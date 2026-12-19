import SwiftUI

@main
struct FlatbedApp: App {
    @StateObject private var editor = Editor()

    var body: some Scene {
        WindowGroup {
            EditorView()
                .environmentObject(editor)
        }
    }
}
