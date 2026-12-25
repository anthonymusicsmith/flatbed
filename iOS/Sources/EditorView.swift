import AVFoundation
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
    @State private var importingMusic = false
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                PreviewArea()
                timeRow
                TimelineStrip()
                    .frame(height: 64)
                editBar
                // Lying sideways there's little height, so an empty tray gives way to the video.
                if heightClass != .compact || !editor.tray.isEmpty { trayRow }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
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
                }
                // Saving is the one main action, so it stands apart from the rest.
                if #available(iOS 26.0, *) { ToolbarSpacer(.fixed, placement: .navigationBarTrailing) }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let p = editor.saveProgress {
                        ProgressView(value: p).frame(width: 44).accessibilityLabel("Saving")
                    } else {
                        Button { editor.saveToPhotos() } label: {
                            Label("Save to Photos", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(editor.isEmpty)
                    }
                }
            }
            .photosPicker(isPresented: $editor.showingPicker, selection: $picks,
                          selectionBehavior: .ordered, matching: .videos, photoLibrary: .shared())
            .onChange(of: picks) { newPicks in importPicks(newPicks) }
            .fileImporter(isPresented: $importingMusic, allowedContentTypes: [.audio]) { result in
                importMusic(result)
            }
            .alert(editor.alert?.title ?? "", isPresented: Binding(
                get: { editor.alert != nil },
                set: { if !$0 { editor.alert = nil } }
            ), presenting: editor.alert) { notice in
                if notice.offersSettings {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { notice in
                if let message = notice.message { Text(message) }
            }
        }
    }

    // MARK: - Pieces

    private var timeRow: some View {
        HStack(spacing: 4) {
            Button { editor.togglePlay() } label: {
                Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .hoverEffect()
            .accessibilityLabel(editor.isPlaying ? "Pause" : "Play")
            .disabled(editor.isEmpty)
            Text("\(Editor.format(editor.playhead)) / \(Editor.format(editor.total))")
                .accessibilityLabel("\(Editor.spoken(editor.playhead)) of \(Editor.spoken(editor.total))")
                .layoutPriority(1)      // the times must never be cut off
            Spacer(minLength: 4)
            if let r = editor.selection {
                // Outlined in the box's yellow; the text itself stays easy to read.
                Text(Editor.format(r.duration))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .overlay(Capsule().strokeBorder(Color.yellow, lineWidth: 2))
                    .accessibilityLabel("Selection, \(Editor.spoken(r.duration))")
            }
            if !editor.markers.isEmpty {
                Menu {
                    ForEach(Array(editor.markers.enumerated()), id: \.offset) { i, m in
                        Button("\(i + 1)    \(Editor.format(m))") { editor.jump(toMarker: i) }
                    }
                } label: {
                    Label("\(editor.markers.count)", systemImage: "bookmark.fill")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .hoverEffect()
                .accessibilityLabel("Markers, \(editor.markers.count)")
            }
            // A toggle button shows "on" with a filled shape, not only a color.
            Toggle(isOn: $editor.looping) {
                Label("Loop", systemImage: "repeat").labelStyle(.iconOnly).frame(minHeight: 30)
            }
            .toggleStyle(.button)
            .hoverEffect()
            .disabled(editor.isEmpty)
        }
        .font(.footnote.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .tint(.primary)
    }

    private var editBar: some View {
        let hasSelection = editor.selection != nil
        let clip = editor.clipUnderPlayhead
        return HStack(spacing: 2) {
            ToolButton(title: "In", icon: "arrow.right.to.line", enabled: !editor.isEmpty) { editor.markIn() }
            ToolButton(title: "Out", icon: "arrow.left.to.line", enabled: !editor.isEmpty) { editor.markOut() }
            ToolButton(title: "Cut", icon: "scissors", enabled: hasSelection) { editor.cut() }
            ToolButton(title: "Copy", icon: "doc.on.doc", enabled: hasSelection) { editor.copy() }
            ToolButton(title: "Delete", icon: "trash", enabled: hasSelection) { editor.delete() }
            ToolButton(title: "Marker", icon: "bookmark", enabled: !editor.isEmpty) { editor.toggleMarker() }
            Menu {
                Section {
                    Button { editor.selectClip(at: editor.playhead) } label: {
                        Label("Select This Clip", systemImage: "rectangle.dashed")
                    }
                    Button { editor.selectAll() } label: { Label("Select All", systemImage: "rectangle.on.rectangle") }
                    Button { editor.trim() } label: { Label("Trim to Selection", systemImage: "timeline.selection") }
                        .disabled(!hasSelection)
                    Button { editor.clearSelection() } label: { Label("Clear Selection", systemImage: "xmark") }
                        .disabled(!hasSelection)
                }
                Section("Clip") {
                    Button { editor.toggleFill() } label: {
                        Label(clip?.fill == false ? "Fill Frame" : "Fit with Black Bars",
                              systemImage: clip?.fill == false ? "arrow.up.left.and.arrow.down.right"
                                                                 : "arrow.down.right.and.arrow.up.left")
                    }
                    Button { editor.recentreCrop() } label: {
                        Label("Center Picture", systemImage: "dot.viewfinder")
                    }
                    .disabled(!editor.canRecenter)
                    Button { editor.toggleClipSound() } label: {
                        Label(clip?.muted == true ? "Clip Sound On" : "Clip Sound Off",
                              systemImage: clip?.muted == true ? "speaker.wave.2" : "speaker.slash")
                    }
                    Button { editor.toggleAutoLevel() } label: {
                        Label(clip?.autoLevel == false ? "Match Volume" : "Keep Original Volume",
                              systemImage: "slider.horizontal.3")
                    }
                }
                Section("Music") {
                    Button { importingMusic = true } label: { Label("Add Music from Files…", systemImage: "music.note") }
                    Button { editor.changeMusicVolume(0.1) } label: { Label("Music Louder", systemImage: "speaker.plus") }
                        .disabled(!editor.canMusicLouder)
                    Button { editor.changeMusicVolume(-0.1) } label: { Label("Music Quieter", systemImage: "speaker.minus") }
                        .disabled(editor.music.isEmpty)
                    Button(role: .destructive) { editor.removeMusic() } label: {
                        Label("Remove Music", systemImage: "trash")
                    }
                    .disabled(editor.music.isEmpty)
                }
                Section("Timeline") {
                    Button { editor.zoom(by: 2) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                        .disabled(editor.zoom >= Editor.maxZoom)
                    Button { editor.zoom(by: 0.5) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                        .disabled(editor.zoom <= 1)
                }
                Section("Frame") {
                    Button { editor.saveFrameToPhotos() } label: { Label("Save Frame to Photos", systemImage: "photo") }
                    Button { editor.copyFrame() } label: { Label("Copy Frame", systemImage: "doc.on.clipboard") }
                }
            } label: {
                ToolLabel(title: "More", icon: "ellipsis")
            }
            .hoverEffect()
            .disabled(editor.isEmpty)
        }
        .tint(.primary)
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
                    editor.alert = Notice(title: "Couldn't Load Those Videos")
                } else {
                    editor.addFiles(urls)
                }
            }
        }
    }

    /// Files-app picks are only readable briefly, so copy them in first.
    private func importMusic(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("music-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "m4a" : url.pathExtension)")
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            editor.addMusic(dest)
        } catch {
            editor.alert = Notice(title: "Couldn't Read That File", message: error.localizedDescription)
        }
    }
}

// MARK: - Video preview with drag-to-crop

/// Plays the video. Tap to play/pause. On a cropped clip, drag the picture
/// to choose what stays in frame; double-tap re-centres it.
struct PreviewArea: View {
    @EnvironmentObject var editor: Editor

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if editor.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "film").font(.largeTitle).foregroundColor(.white.opacity(0.7))
                            .accessibilityHidden(true)
                        Button("Add Videos") { editor.showingPicker = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(editor.isImporting)
                    }
                } else {
                    PlayerLayerView(player: editor.player)
                        .accessibilityElement()
                        .accessibilityLabel("Video")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint(editor.isPlaying ? "Pauses" : "Plays")
                        .accessibilityAction { editor.togglePlay() }
                }
                if editor.isImporting {
                    ProgressView().tint(.white).controlSize(.large).accessibilityLabel("Adding videos")
                }
                if editor.croppableClip != nil, !editor.isPlaying {
                    VStack {
                        Spacer()
                        Label("Drag to reframe", systemImage: "hand.draw")
                            .font(.caption2)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(8)
                    }
                    .allowsHitTesting(false)
                }
                if let toast = editor.toast {
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { v in
                        // Screen points → output pixels for the shown (aspect-fit) picture.
                        let rs = editor.renderSize
                        guard rs.width > 0, rs.height > 0 else { return }
                        let k = min(geo.size.width / rs.width, geo.size.height / rs.height)
                        guard k > 0 else { return }
                        editor.dragCrop(by: CGSize(width: v.translation.width / k,
                                                   height: v.translation.height / k))
                    }
                    .onEnded { _ in editor.endCropDrag() }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { editor.recentreCrop() })
            .simultaneousGesture(TapGesture().onEnded { if !editor.isEmpty { editor.togglePlay() } })
            .animation(.easeInOut(duration: 0.2), value: editor.toast)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// A bare video layer, so taps and drags reach Flatbed instead of the
/// system player's own controls.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    /// The most recent video layer, for the automated check in demo mode.
    static weak var lastLayer: AVPlayerLayer?

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        PlayerLayerView.lastLayer = v.playerLayer
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ uiView: LayerView, context: Context) {
        // SwiftUI calls this on every refresh (many times a second while
        // playing). Re-attaching the player each time stops it drawing.
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}

// MARK: - Buttons and tray

struct ToolButton: View {
    let title: String
    let icon: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ToolLabel(title: title, icon: icon)
        }
        .hoverEffect()
        .disabled(!enabled)
    }
}

/// Icon over name. Seven share a phone's width, so past a point the text stops
/// growing and a long press shows it large instead, as in system tab bars.
struct ToolLabel: View {
    let title: String
    let icon: String

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.body).frame(height: 24)
            Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: icon) }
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
                .font(.caption2.monospacedDigit())
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.6))
                .foregroundColor(.white)
                .cornerRadius(4)
                .padding(4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Copied clip, \(Editor.spoken(clip.duration))")
        .accessibilityHint("Pastes it at the playhead")
    }
}

// MARK: - Filmstrip timeline

/// Fetches frames for the strip in the background.
final class Filmstrip: ObservableObject {
    @Published private(set) var images: [Int: UIImage] = [:]
    @Published private(set) var count = 0
    private var key = ""
    private var generator: AVAssetImageGenerator?

    func update(build: Timeline.Built?, id: UUID, duration: Double, width: CGFloat, height: CGFloat) {
        guard let build, let vc = build.videoComposition, duration > 0, width > 20, height > 0 else {
            generator?.cancelAllCGImageGeneration()
            images = [:]; count = 0; key = ""
            return
        }
        let rs = vc.renderSize
        let aspect = rs.height > 0 ? rs.width / rs.height : 16.0 / 9.0
        let n = min(150, max(1, Int(ceil(width / max(24, height * aspect)))))
        let newKey = "\(id)-\(n)"
        guard newKey != key else { return }
        key = newKey
        generator?.cancelAllCGImageGeneration()
        images = [:]
        count = n

        let gen = AVAssetImageGenerator(asset: build.composition)
        gen.videoComposition = vc
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: width / CGFloat(n) * 3, height: height * 3)
        let slack = CMTime(seconds: max(0.05, duration / Double(n) / 2), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = slack
        gen.requestedTimeToleranceAfter = slack
        generator = gen
        let times = (0..<n).map { CMTime(seconds: (Double($0) + 0.5) / Double(n) * duration, preferredTimescale: 600) }
        gen.generateCGImagesAsynchronously(forTimes: times.map { NSValue(time: $0) }) {
            [weak self] requested, image, _, result, _ in
            guard result == .succeeded, let image, let i = times.firstIndex(of: requested) else { return }
            let ui = UIImage(cgImage: image)
            DispatchQueue.main.async {
                guard let self, self.key == newKey else { return }
                self.images[i] = ui
            }
        }
    }
}

/// Frames, clip joins, the yellow In/Out box with handles, numbered markers,
/// music bars and the playhead. Drag to scrub; drag a yellow handle to move
/// that edge; both snap to markers and clip joins. Pinch to zoom in: while
/// zoomed the playhead stays centred and sliding moves the timeline under it.
struct TimelineStrip: View {
    @EnvironmentObject var editor: Editor
    @StateObject private var filmstrip = Filmstrip()
    @State private var dragEdge: Bool?          // true = In handle, false = Out handle
    @State private var dragging = false
    @State private var pinching = false
    @State private var frozenStart: Double?
    @State private var dragStartPlayhead: Double = 0
    @State private var rangeAnchor: CMTime?

    private let handleGrab: CGFloat = 24
    private let snapDistance: CGFloat = 10

    private var zoom: CGFloat { editor.zoom }
    private var zoomed: Bool { zoom > 1.01 }

    /// The stretch of time the strip shows: everything, or (zoomed) a window
    /// centred on the playhead.
    private func window() -> (start: Double, dur: Double) {
        let total = editor.total.seconds
        guard total > 0 else { return (0, 1) }
        guard zoomed else { return (0, total) }
        let dur = total / Double(zoom)
        return (frozenStart ?? (editor.playhead.seconds - dur / 2), dur)
    }

    private var spokenValue: String {
        var v = "\(Editor.spoken(editor.playhead)) of \(Editor.spoken(editor.total))"
        if let r = editor.selection {
            v += ". Selected from \(Editor.spoken(r.start)) to \(Editor.spoken(r.end))"
        }
        return v
    }

    private func x(_ t: CMTime, _ w: CGFloat) -> CGFloat {
        guard t.isNumeric else { return 0 }
        let win = window()
        return CGFloat((t.seconds - win.start) / win.dur) * w
    }

    private func time(_ x: CGFloat, _ w: CGFloat) -> CMTime {
        let total = editor.total.seconds
        guard total > 0, w > 0 else { return .zero }
        let win = window()
        let s = max(0, min(total, win.start + Double(x / w) * win.dur))
        return CMTime(seconds: s, preferredTimescale: 600)
    }

    private func snapped(_ t: CMTime, _ w: CGFloat) -> CMTime {
        let px = x(t, w)
        var best: (CMTime, CGFloat)?
        for c in editor.snapPoints {
            let d = abs(x(c, w) - px)
            if d <= snapDistance, d < (best?.1 ?? .infinity) { best = (c, d) }
        }
        return best?.0 ?? t
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let trackH = geo.size.height - 12
            let b = Timeline.boundaries(editor.segments)
            let stripW = w * zoom
            ZStack(alignment: .topLeading) {
                // Frames (the whole video, stretched by the zoom and slid into view)
                HStack(spacing: 0) {
                    ForEach(0..<filmstrip.count, id: \.self) { i in
                        Group {
                            if let img = filmstrip.images[i] {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color.gray.opacity(0.35)
                            }
                        }
                        .frame(width: stripW / CGFloat(max(filmstrip.count, 1)), height: trackH)
                        .clipped()
                    }
                }
                .frame(width: stripW, height: trackH, alignment: .leading)
                .background(Color.secondary.opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .offset(x: x(.zero, w), y: 6)

                // Clip joins
                ForEach(Array(b.dropFirst().dropLast().enumerated()), id: \.offset) { _, t in
                    Rectangle().fill(Color.white).frame(width: 2, height: trackH)
                        .overlay(Rectangle().stroke(Color.black, lineWidth: 0.5))
                        .offset(x: x(t, w) - 1, y: 6)
                }

                // Music
                ForEach(Array(editor.musicRanges.enumerated()), id: \.offset) { _, r in
                    RoundedRectangle(cornerRadius: 2).fill(Color.green)
                        .frame(width: max(2, x(r.end, w) - x(r.start, w)), height: 5)
                        .offset(x: x(r.start, w), y: 6 + trackH - 7)
                }

                // Yellow In/Out box: dim outside, outline, grab handles
                if let r = editor.selection {
                    let x0 = x(r.start, w), x1 = max(x(r.end, w), x0 + 2)
                    Color.black.opacity(0.45).frame(width: max(0, x0 - x(.zero, w)), height: trackH)
                        .offset(x: x(.zero, w), y: 6)
                    Color.black.opacity(0.45).frame(width: max(0, x(editor.total, w) - x1), height: trackH)
                        .offset(x: x1, y: 6)
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color.yellow, lineWidth: 3)
                        .frame(width: x1 - x0, height: trackH + 8)
                        .offset(x: x0, y: 2)
                    ForEach([x0, x1 - 10], id: \.self) { hx in
                        RoundedRectangle(cornerRadius: 3).fill(Color.yellow)
                            .frame(width: 10, height: trackH + 8)
                            .overlay(Capsule().fill(Color.black.opacity(0.45)).frame(width: 2, height: 14))
                            .frame(width: 22).contentShape(Rectangle())
                            .offset(x: hx - 6, y: 2)
                    }
                }

                // Markers
                ForEach(Array(editor.markers.enumerated()), id: \.offset) { i, m in
                    let mx = x(m, w)
                    Rectangle().fill(Color.blue).frame(width: 2, height: trackH).offset(x: mx - 1, y: 6)
                    Text("\(i + 1)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 3)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 3))
                        .offset(x: mx - 1, y: 7)
                }

                // Playhead
                Rectangle().fill(Color.red).frame(width: 2, height: geo.size.height)
                    .offset(x: x(editor.playhead, w) - 1)

                if zoomed {
                    Text(String(format: "%.0f×", zoom))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                        .offset(x: w - 34, y: -2)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard !pinching, editor.total.seconds > 0, w > 0 else { return }
                if !dragging {
                    dragging = true
                    editor.pause()
                    dragEdge = nil
                    dragStartPlayhead = editor.playhead.seconds
                    if let r = editor.selection {
                        let d0 = abs(v.startLocation.x - x(r.start, w))
                        let d1 = abs(v.startLocation.x - x(r.end, w))
                        if min(d0, d1) <= handleGrab { dragEdge = d0 <= d1 }
                    }
                    // ⌥-drag (hardware keyboard) draws a new In/Out box, as on the Mac.
                    if dragEdge == nil, Editor.optionHeld {
                        rangeAnchor = snapped(time(v.startLocation.x, w), w)
                    }
                    // Hold the zoomed view still while a handle or box is dragged.
                    if zoomed, dragEdge != nil || rangeAnchor != nil { frozenStart = window().start }
                }
                let minLength = CMTime(value: 1, timescale: 30)
                if let isStart = dragEdge, let r = editor.selection {
                    let t = snapped(time(v.location.x, w), w)
                    if isStart {
                        let s = max(.zero, min(t, r.end - minLength))
                        editor.setRange(s, r.end)
                        editor.seek(s)
                    } else {
                        let e = min(editor.total, max(t, r.start + minLength))
                        editor.setRange(r.start, e)
                        editor.seek(e)
                    }
                } else if let a = rangeAnchor {
                    let t = snapped(time(v.location.x, w), w)
                    let lo = min(a, t), hi = max(a, t)
                    if hi - lo >= minLength { editor.setRange(lo, hi) } else { editor.clearSelection() }
                    editor.seek(t)
                } else if zoomed {
                    // Slide the timeline under the centred playhead.
                    let dur = editor.total.seconds / Double(zoom)
                    let s = dragStartPlayhead - Double(v.translation.width / w) * dur
                    editor.seek(CMTime(seconds: max(0, min(editor.total.seconds, s)), preferredTimescale: 600))
                } else {
                    editor.seek(snapped(time(v.location.x, w), w))
                }
            }.onEnded { _ in
                dragging = false
                dragEdge = nil
                rangeAnchor = nil
                frozenStart = nil
            })
            .simultaneousGesture(MagnificationGesture()
                .onChanged { scale in
                    pinching = true
                    editor.zoom = max(1, min(Editor.maxZoom, editor.settledZoom * scale))
                }
                .onEnded { _ in
                    pinching = false
                    editor.zoom(by: 1)      // settles, snapping to 1× when nearly there
                })
            // Double-tap a clip to select all of it.
            .simultaneousGesture(TapGesture(count: 2).onEnded { editor.selectClip(at: editor.playhead) })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Timeline")
            .accessibilityValue(spokenValue)
            .accessibilityHint("Swipe up or down to move one second")
            .accessibilityAdjustableAction { editor.step(back: $0 == .decrement, big: true) }
            .task(id: "\(editor.buildID)-\(Int(w))-\(Int(editor.settledZoom * 4))") {
                filmstrip.update(build: editor.currentBuild, id: editor.buildID,
                                 duration: editor.total.seconds, width: w * editor.settledZoom, height: trackH)
            }
        }
    }
}

