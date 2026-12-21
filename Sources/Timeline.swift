import AVFoundation

/// One piece of a video: a time range taken from a source file.
/// A document is just an ordered list of these, so cut / copy / paste
/// are simple list operations and nothing is re-encoded until you save.
struct Segment {
    let asset: AVAsset
    let range: CMTimeRange
    /// Fill the frame (crop the edges) instead of fitting inside it with
    /// black bars. Set per clip, so each clip can be cropped on its own.
    var fill: Bool = false
    /// Which part of a filled clip stays in frame: -1…1 on each axis, 0 is
    /// centred. +x shows more of the left side, +y more of the top.
    var cropOffset: CGPoint = .zero
    /// This clip's own sound is switched off.
    var muted: Bool = false
    /// Turn this clip up or down to match the first clip's loudness.
    var autoLevel: Bool = true
    var duration: CMTime { range.duration }
}

/// A music or voiceover file laid under the video, starting at `at` on the
/// timeline. It plays over whatever clips are there and stops at the end.
struct MusicClip {
    let asset: AVAsset
    var at: CMTime
    /// How far into the audio file playback starts (after edits trim its start).
    var offset: CMTime = .zero
    /// 0…1. Music Louder / Quieter change this.
    var volume: Float = 1
    /// How much of the file is left to play from `offset`.
    var duration: CMTime { asset.duration - offset }
}

/// Keeping music in step with edits, the way markers are.
/// Music that spans a cut keeps playing straight through it (no jump in the
/// song); music that starts inside a removed section loses that part.
enum MusicEdits {
    static func inserting(_ music: [MusicClip], _ d: CMTime, at t: CMTime) -> [MusicClip] {
        music.map { var c = $0; if c.at >= t { c.at = c.at + d }; return c }
    }

    static func removing(_ music: [MusicClip], _ r: CMTimeRange) -> [MusicClip] {
        music.compactMap {
            var c = $0
            if c.at >= r.end {
                c.at = c.at - r.duration
            } else if c.at >= r.start {
                c.offset = c.offset + (r.end - c.at)
                c.at = r.start
            }
            return c.duration > .zero ? c : nil
        }
    }

    static func trimming(_ music: [MusicClip], to r: CMTimeRange) -> [MusicClip] {
        music.compactMap {
            var c = $0
            guard c.at < r.end else { return nil }
            if c.at < r.start {
                c.offset = c.offset + (r.start - c.at)
                c.at = .zero
            } else {
                c.at = c.at - r.start
            }
            return c.duration > .zero ? c : nil
        }
    }

    static func changingVolume(_ music: [MusicClip], by delta: Float) -> [MusicClip] {
        music.map { var c = $0; c.volume = max(0, min(1, ((c.volume + delta) * 10).rounded() / 10)); return c }
    }
}

enum Loader {
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    /// A whole file as a single segment, or nil if AVFoundation can't play it.
    static func wholeFile(_ url: URL) -> Segment? {
        let a = asset(url)
        guard a.isPlayable, a.duration.isNumeric, a.duration > .zero else { return nil }
        // New clips fill the frame by default: the first clip sets the frame
        // size and everything added after is cropped to match. F flips a clip
        // back to fitting with black bars.
        return Segment(asset: a, range: CMTimeRange(start: .zero, duration: a.duration), fill: true)
    }
}

enum Timeline {
    static func duration(_ segs: [Segment]) -> CMTime {
        segs.reduce(CMTime.zero) { $0 + $1.duration }
    }

    /// Start time of every segment, plus the end of the last one.
    static func boundaries(_ segs: [Segment]) -> [CMTime] {
        var out: [CMTime] = [.zero]
        var cursor = CMTime.zero
        for s in segs { cursor = cursor + s.duration; out.append(cursor) }
        return out
    }

    static func split(_ segs: [Segment], at t: CMTime) -> (left: [Segment], right: [Segment]) {
        var left: [Segment] = [], right: [Segment] = []
        var cursor = CMTime.zero
        for s in segs {
            let end = cursor + s.duration
            if end <= t {
                left.append(s)
            } else if cursor >= t {
                right.append(s)
            } else {
                let offset = t - cursor
                left.append(Segment(asset: s.asset,
                                    range: CMTimeRange(start: s.range.start, duration: offset),
                                    fill: s.fill, cropOffset: s.cropOffset, muted: s.muted, autoLevel: s.autoLevel))
                right.append(Segment(asset: s.asset,
                                     range: CMTimeRange(start: s.range.start + offset,
                                                        duration: s.duration - offset),
                                     fill: s.fill, cropOffset: s.cropOffset, muted: s.muted, autoLevel: s.autoLevel))
            }
            cursor = end
        }
        return (left, right)
    }

    static func extract(_ segs: [Segment], _ r: CMTimeRange) -> [Segment] {
        split(split(segs, at: r.start).right, at: r.duration).left
    }

    static func remove(_ segs: [Segment], _ r: CMTimeRange) -> [Segment] {
        split(segs, at: r.start).left + split(segs, at: r.end).right
    }

    static func insert(_ clip: [Segment], into segs: [Segment], at t: CMTime) -> [Segment] {
        let parts = split(segs, at: t)
        return parts.left + clip + parts.right
    }

    /// Drop empty pieces and glue back together neighbours that came from
    /// the same file and follow on from each other.
    /// Index of the clip playing at time t (the last clip if t is at the end).
    static func index(at t: CMTime, in segs: [Segment]) -> Int? {
        guard !segs.isEmpty else { return nil }
        var cursor = CMTime.zero
        for (i, s) in segs.enumerated() {
            cursor = cursor + s.duration
            if t < cursor { return i }
        }
        return segs.count - 1
    }

    /// Indices of every clip that overlaps the range.
    static func indices(overlapping r: CMTimeRange, in segs: [Segment]) -> [Int] {
        var out: [Int] = []
        var cursor = CMTime.zero
        for (i, s) in segs.enumerated() {
            let end = cursor + s.duration
            if end > r.start && cursor < r.end { out.append(i) }
            cursor = end
        }
        return out
    }

    static func normalize(_ segs: [Segment]) -> [Segment] {
        var out: [Segment] = []
        for s in segs where s.duration > .zero {
            if let last = out.last, last.asset === s.asset, last.fill == s.fill,
               last.cropOffset == s.cropOffset, last.muted == s.muted,
               last.autoLevel == s.autoLevel,
               last.range.end == s.range.start {
                out[out.count - 1] = Segment(asset: s.asset,
                                             range: CMTimeRange(start: last.range.start, end: s.range.end),
                                             fill: s.fill, cropOffset: s.cropOffset, muted: s.muted,
                                             autoLevel: s.autoLevel)
            } else {
                out.append(s)
            }
        }
        return out
    }

    // MARK: - Building something AVFoundation can play and save

    struct Built {
        let composition: AVMutableComposition
        let videoComposition: AVMutableVideoComposition?
        /// Volume matching for the clips' sound; nil when nothing needs changing.
        var audioMix: AVMutableAudioMix? = nil
    }

    /// Lays the segments end to end. Video alternates between two tracks so
    /// each clip keeps its own rotation and is scaled to fit the frame size
    /// of the first clip (handy when mixing iPhone and screen recordings).
    static func build(_ segs: [Segment], music: [MusicClip] = []) -> Built {
        let comp = AVMutableComposition()
        var videoTracks: [AVMutableCompositionTrack] = []
        let audioTrack = comp.addMutableTrack(withMediaType: .audio,
                                              preferredTrackID: kCMPersistentTrackID_Invalid)
        var instructions: [AVMutableVideoCompositionInstruction] = []
        var renderSize: CGSize?
        var frameDuration = CMTime(value: 1, timescale: 30)
        var hasAudio = false
        var cursor = CMTime.zero

        for (i, s) in segs.enumerated() {
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: cursor, duration: s.duration)

            if let src = s.asset.tracks(withMediaType: .video).first {
                if renderSize == nil {
                    let size = orientedSize(src)
                    renderSize = CGSize(width: max(2, size.width.rounded()),
                                        height: max(2, size.height.rounded()))
                    let fps = src.nominalFrameRate
                    if fps > 1 { frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps.rounded())) }
                }
                while videoTracks.count <= i % 2,
                      let t = comp.addMutableTrack(withMediaType: .video,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
                    videoTracks.append(t)
                }
                let usable = s.range.intersection(src.timeRange)
                if videoTracks.count > i % 2, !usable.isEmpty {
                    let track = videoTracks[i % 2]
                    let at = cursor + (usable.start - s.range.start)
                    if (try? track.insertTimeRange(usable, of: src, at: at)) != nil {
                        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                        layer.setTransform(fitTransform(src, into: renderSize!, fill: s.fill, offset: s.cropOffset), at: cursor)
                        instruction.layerInstructions = [layer]
                    }
                }
            }

            if let audioTrack, !s.muted, let src = s.asset.tracks(withMediaType: .audio).first {
                let usable = s.range.intersection(src.timeRange)
                if !usable.isEmpty {
                    let at = cursor + (usable.start - s.range.start)
                    if (try? audioTrack.insertTimeRange(usable, of: src, at: at)) != nil { hasAudio = true }
                }
            }

            instructions.append(instruction)
            cursor = cursor + s.duration
        }

        if !hasAudio, let audioTrack { comp.removeTrack(audioTrack) }

        // Match each clip's loudness to the first clip with sound.
        var mixParams: [AVMutableAudioMixInputParameters] = []
        if hasAudio, let audioTrack {
            let reference = segs.first { !$0.muted && !$0.asset.tracks(withMediaType: .audio).isEmpty }
                .flatMap { Loudness.shared.level(for: $0.asset) }
            var entries: [(Double, Double, Float)] = []
            var t = CMTime.zero
            for s in segs {
                var g: Float = 1
                if s.autoLevel, !s.muted, let reference, let level = Loudness.shared.level(for: s.asset) {
                    let db = max(-18, min(18, reference - level))
                    g = powf(10, db / 20)
                }
                entries.append((t.seconds, (t + s.duration).seconds, g))
                t = t + s.duration
            }
            if entries.contains(where: { abs($0.2 - 1) > 0.02 }), let tap = LevelTap.make(GainSchedule(entries)) {
                let params = AVMutableAudioMixInputParameters(track: audioTrack)
                params.audioTapProcessor = tap
                mixParams.append(params)
            }
        }

        // Music and voiceovers each get their own audio track, mixed in on
        // top of the clips' sound and cut off where the video ends.
        let total = cursor
        for m in music where m.at < total {
            guard let src = m.asset.tracks(withMediaType: .audio).first,
                  let track = comp.addMutableTrack(withMediaType: .audio,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let length = min(src.timeRange.duration - m.offset, total - m.at)
            guard length > .zero else { comp.removeTrack(track); continue }
            let range = CMTimeRange(start: src.timeRange.start + m.offset, duration: length)
            if (try? track.insertTimeRange(range, of: src, at: m.at)) == nil {
                comp.removeTrack(track)
            } else if m.volume < 0.999 {
                let params = AVMutableAudioMixInputParameters(track: track)
                params.setVolume(m.volume, at: .zero)
                mixParams.append(params)
            }
        }
        var audioMix: AVMutableAudioMix?
        if !mixParams.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = mixParams
            audioMix = mix
        }

        var videoComposition: AVMutableVideoComposition?
        if let renderSize, !videoTracks.isEmpty {
            let vc = AVMutableVideoComposition()
            vc.renderSize = renderSize
            vc.frameDuration = frameDuration
            // Plain HD (Rec. 709) colour: otherwise the iPhone's screen layer
            // can be handed frames in a format it rejects ("image queue does
            // not support this pixel format") and playback stops.
            vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            #if os(iOS)
            vc.customVideoCompositorClass = BGRACompositor.self
            #endif
            vc.instructions = instructions
            videoComposition = vc
        }
        return Built(composition: comp, videoComposition: videoComposition, audioMix: audioMix)
    }

    static func orientedSize(_ track: AVAssetTrack) -> CGSize {
        let r = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }

    static func fitTransform(_ track: AVAssetTrack, into size: CGSize, fill: Bool = false,
                             offset: CGPoint = .zero) -> CGAffineTransform {
        let r = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        guard r.width > 0, r.height > 0 else { return track.preferredTransform }
        let scale = fill ? max(size.width / r.width, size.height / r.height)
                         : min(size.width / r.width, size.height / r.height)
        // Centred by default; a crop offset slides the picture within the
        // part that overflows the frame (only when filling).
        let ox = fill ? max(-1, min(1, offset.x)) : 0
        let oy = fill ? max(-1, min(1, offset.y)) : 0
        let dx = (size.width - r.width * scale) / 2 * (1 - ox)
        let dy = (size.height - r.height * scale) / 2 * (1 - oy)
        return track.preferredTransform
            .concatenating(CGAffineTransform(translationX: -r.minX, y: -r.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: dx, y: dy))
    }

    /// How far (in output pixels) a filled clip overflows the frame on each
    /// axis, i.e. how much room there is to slide it. Zero when fitting.
    static func cropOverflow(_ seg: Segment, renderSize: CGSize) -> CGSize {
        guard seg.fill, let track = seg.asset.tracks(withMediaType: .video).first else { return .zero }
        let r = orientedSize(track)
        guard r.width > 0, r.height > 0 else { return .zero }
        let scale = max(renderSize.width / r.width, renderSize.height / r.height)
        return CGSize(width: max(0, r.width * scale - renderSize.width),
                      height: max(0, r.height * scale - renderSize.height))
    }
}
