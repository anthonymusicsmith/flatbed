// Checks that music follows edits and that music volume reaches the mix.
// Usage: music-test <video.mp4> <audio-or-video-with-sound.mp4>
import AVFoundation

let args = CommandLine.arguments
guard args.count == 3, let video = Loader.wholeFile(URL(fileURLWithPath: args[1])) else {
    print("FAIL: inputs"); exit(1)
}
let song = Loader.asset(URL(fileURLWithPath: args[2]))
func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
func near(_ a: CMTime, _ b: Double) -> Bool { abs(a.seconds - b) < 0.01 }
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failures += 1 } }

let m = [MusicClip(asset: song, at: t(4))]
check(near(MusicEdits.inserting(m, t(2), at: t(1))[0].at, 6), "paste before music shifts it later")
check(near(MusicEdits.inserting(m, t(2), at: t(5))[0].at, 4), "paste after music start leaves it")
check(near(MusicEdits.removing(m, CMTimeRange(start: t(0), end: t(2)))[0].at, 2), "cut before music shifts it earlier")
let inside = MusicEdits.removing(m, CMTimeRange(start: t(3), end: t(5)))[0]
check(near(inside.at, 3) && near(inside.offset, 1), "cut over music start trims its beginning")
let trimmed = MusicEdits.trimming(m, to: CMTimeRange(start: t(5), end: t(8)))[0]
check(near(trimmed.at, 0) && near(trimmed.offset, 1), "trim keeps the right part of the song")
check(MusicEdits.trimming(m, to: CMTimeRange(start: t(0), end: t(3))).isEmpty, "trim before music drops it")
let quieter = MusicEdits.changingVolume(m, by: -0.3)
check(abs(quieter[0].volume - 0.7) < 0.001, "Music Quieter by 30% gives 70%")
check(MusicEdits.changingVolume(m, by: 0.1)[0].volume == 1, "Music Louder stops at 100%")

let built = Timeline.build([video], music: quieter)
let musicParams = built.audioMix?.inputParameters.first { p in
    var v: Float = 0, e: Float = 0, r = CMTimeRange()
    return p.getVolumeRamp(for: .zero, startVolume: &v, endVolume: &e, timeRange: &r) && abs(v - 0.7) < 0.001
}
check(musicParams != nil, "music volume reaches the audio mix")
check(built.composition.tracks(withMediaType: .audio).count >= 2, "music gets its own track")

if failures == 0 { print("PASS: music") } else { print("FAIL: \(failures) music checks"); exit(1) }
