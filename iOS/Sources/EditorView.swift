import AVKit
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A video picked from Photos, copied into the app's temporary folder.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("import-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

struct EditorView: View {
    @EnvironmentObject var editor: Editor
    @State private var picks: [PhotosPickerItem] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                preview
                timeRow
                TimelineStrip()
                    .frame(height: 52)
                editBar
                trayRow
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .navigationTitle("Flatbed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    PhotosPicker(selection: $picks, selectionBehavior: .ordered,
                                 matching: .videos, photoLibrary: .shared()) {
                        Label("Add Videos", systemImage: "plus")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { editor.undo() } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!editor.canUndo)
                    Button { editor.redo() } label: {
                        Label("Redo", systemImage: "arrow.uturn.forward")
                    }
                    .disabled(!editor.canRedo)
                    if let p = editor.saveProgress {
                        ProgressView(value: p).frame(width: 44)
                    } else {
                        Button { editor.saveToPhotos() } label: {
                            Label("Save to Photos", systemImage: "square.and.arrow.down")
                        }
                        .disabled(editor.isEmpty)
                    }
                }
            }
            .onChange(of: picks) { newPicks in importPicks(newPicks) }
            .alert(editor.alert ?? "", isPresented: Binding(
                get: { editor.alert != nil },
                set: { if !$0 { editor.alert = nil } }
            )) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    // MARK: - Pieces

    private var preview: some View {
        ZStack {
            Color.black
            if editor.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "film")
                        .font(.system(size: 40))
                    Text("Tap + to add videos from Photos")
                        .font(.headline)
                }
                .foregroundColor(.white.opacity(0.7))
            } else {
                VideoPlayer(player: editor.player)
            }
            if editor.isImporting {
                ProgressView().tint(.white).scaleEffect(1.4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var timeRow: some View {
        HStack {
            Button { editor.togglePlay() } label: {
                Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 32)
            }
            .disabled(editor.isEmpty)
            Text("\(Editor.format(editor.playhead)) / \(Editor.format(editor.total))")
                .font(.system(.footnote, design: .monospaced))
            Spacer()
            if let r = editor.selection {
                Text("Selected \(Editor.format(r.duration))")
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundColor(.accentColor)
            }
        }
    }

    private var editBar: some View {
        let hasSelection = editor.selection != nil
        return HStack(spacing: 4) {
            ToolButton(title: "In", icon: "arrow.right.to.line", enabled: !editor.isEmpty) { editor.markIn() }
            ToolButton(title: "Out", icon: "arrow.left.to.line", enabled: !editor.isEmpty) { editor.markOut() }
            ToolButton(title: "Cut", icon: "scissors", enabled: hasSelection) { editor.cut() }
            ToolButton(title: "Copy", icon: "doc.on.doc", enabled: hasSelection) { editor.copy() }
            ToolButton(title: "Delete", icon: "trash", enabled: hasSelection) { editor.delete() }
            ToolButton(title: "Trim", icon: "crop", enabled: hasSelection) { editor.trim() }
        }
    }

    private var trayRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(editor.tray.isEmpty ? "Copied clips appear here" : "Tap a clip to paste it at the playhead")
                .font(.caption)
                .foregroundColor(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if editor.tray.isEmpty {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
                            .frame(width: 96, height: 60)
                    }
                    ForEach(editor.tray) { clip in
                        Button { editor.paste(clip) } label: { TrayChip(clip: clip) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) { editor.removeFromTray(clip) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Importing

    private func importPicks(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        picks = []
        editor.isImporting = true
        let editor = self.editor
        Task {
            var urls: [URL] = []
            for item in items {
                if let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                    urls.append(movie.url)
                }
            }
            await MainActor.run {
                editor.isImporting = false
                if urls.isEmpty {
                    editor.alert = "Flatbed couldn't load those videos."
                } else {
                    editor.addFiles(urls)
                }
            }
        }
    }
}

struct ToolButton: View {
    let title: String
    let icon: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 18))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(!enabled)
    }
}

struct TrayChip: View {
    let clip: TrayClip

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let img = clip.thumbnail {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.3)
                }
            }
            .frame(width: 96, height: 60)
            .clipped()
            Text(Editor.format(clip.duration))
                .font(.system(size: 10, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.6))
                .foregroundColor(.white)
                .cornerRadius(4)
                .padding(4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Clip blocks, selection, in/out marks and playhead. Drag to scrub.
struct TimelineStrip: View {
    @EnvironmentObject var editor: Editor

    private func xPos(_ t: CMTime, _ width: CGFloat) -> CGFloat {
        let total = editor.total.seconds
        guard total > 0, t.isNumeric else { return 0 }
        return CGFloat(max(0, min(1, t.seconds / total))) * width
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let b = Timeline.boundaries(editor.segments)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.2))
                ForEach(0..<max(0, b.count - 1), id: \.self) { i in
                    Rectangle()
                        .fill(i % 2 == 0 ? Color.blue.opacity(0.6) : Color.teal.opacity(0.6))
                        .frame(width: max(1, xPos(b[i + 1], w) - xPos(b[i], w)))
                        .offset(x: xPos(b[i], w))
                }
                if let r = editor.selection {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.3))
                        .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1.5))
                        .frame(width: max(2, xPos(r.end, w) - xPos(r.start, w)))
                        .offset(x: xPos(r.start, w))
                }
                ForEach([editor.inPoint, editor.outPoint].compactMap { $0 }, id: \.seconds) { t in
                    Rectangle().fill(Color.yellow).frame(width: 2).offset(x: xPos(t, w) - 1)
                }
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 2)
                    .offset(x: xPos(editor.playhead, w) - 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let total = editor.total.seconds
                guard total > 0, w > 0 else { return }
                editor.pause()
                let f = Double(max(0, min(1, v.location.x / w)))
                editor.seek(CMTime(seconds: f * total, preferredTimescale: 600))
            })
        }
    }
}
