// Joins a loud clip and a quiet clip, saves through Flatbed's engine with
// volume matching, then measures each half of the result.
// Usage: level-test <loud.mp4> <quiet.mp4> <out.m4a>
import AVFoundation

let args = CommandLine.arguments
guard args.count == 4,
      let loud = Loader.wholeFile(URL(fileURLWithPath: args[1])),
      let quiet = Loader.wholeFile(URL(fileURLWithPath: args[2])) else {
    print("FAIL: could not open inputs"); exit(1)
}
Loudness.shared.measureNow(loud.asset)
Loudness.shared.measureNow(quiet.asset)
print(String(format: "input levels: loud %.1f dB, quiet %.1f dB",
             Loudness.shared.level(for: loud.asset) ?? .nan,
             Loudness.shared.level(for: quiet.asset) ?? .nan))

let built = Timeline.build([loud, quiet])
print("audio mix present:", built.audioMix != nil)
let out = URL(fileURLWithPath: args[3])
try? FileManager.default.removeItem(at: out)
let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetAppleM4A)!
session.outputURL = out
session.outputFileType = .m4a
session.audioMix = built.audioMix
let done = DispatchSemaphore(value: 0)
session.exportAsynchronously { done.signal() }
done.wait()
guard session.status == .completed else { print("FAIL: export", session.error as Any); exit(1) }

// Measure each half of the output separately.
let result = AVURLAsset(url: out)
let half = CMTimeMultiplyByRatio(result.duration, multiplier: 1, divisor: 2)
func level(_ range: CMTimeRange) -> Float? {
    let comp = AVMutableComposition()
    let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
    try? t.insertTimeRange(range, of: result.tracks(withMediaType: .audio)[0], at: .zero)
    return Loudness.measure(comp)
}
let a = level(CMTimeRange(start: .zero, duration: half)) ?? .nan
let b = level(CMTimeRange(start: half, duration: half)) ?? .nan
print(String(format: "output levels: first half %.1f dB, second half %.1f dB (difference %.1f dB)", a, b, abs(a - b)))
if abs(a - b) < 2 { print("PASS: volumes matched") } else { print("FAIL: volumes not matched"); exit(1) }
