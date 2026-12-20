import AVFoundation
import Accelerate
import MediaToolbox

/// Measures how loud each source file is (once, in the background) so clips
/// can be turned up or down to match each other.
final class Loudness {
    static let shared = Loudness()
    /// Posted on the main queue when a measurement finishes.
    static let updated = Notification.Name("FlatbedLoudnessUpdated")

    private let lock = NSLock()
    private var levels: [ObjectIdentifier: Float] = [:]      // dBFS; .nan = silent / unreadable
    private var assets: [ObjectIdentifier: AVAsset] = [:]    // keeps ids from being reused
    private var pending: Set<ObjectIdentifier> = []
    private let queue = DispatchQueue(label: "flatbed.loudness", qos: .utility)

    /// Average loudness of the file in dBFS, or nil if not measured yet or silent.
    func level(for asset: AVAsset) -> Float? {
        lock.lock(); defer { lock.unlock() }
        guard let v = levels[ObjectIdentifier(asset)], !v.isNaN else { return nil }
        return v
    }

    /// Starts measuring in the background if this file hasn't been measured.
    func measureIfNeeded(_ asset: AVAsset) {
        let id = ObjectIdentifier(asset)
        lock.lock()
        let skip = levels[id] != nil || pending.contains(id)
        if !skip { pending.insert(id); assets[id] = asset }
        lock.unlock()
        guard !skip else { return }
        queue.async { [weak self] in
            let v = Self.measure(asset) ?? .nan
            self?.store(v, for: id)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.updated, object: nil) }
        }
    }

    /// Measures right now on the calling thread (used when saving).
    func measureNow(_ asset: AVAsset) {
        let id = ObjectIdentifier(asset)
        lock.lock()
        let done = levels[id] != nil
        if !done { assets[id] = asset }
        lock.unlock()
        guard !done else { return }
        store(Self.measure(asset) ?? .nan, for: id)
    }

    private func store(_ v: Float, for id: ObjectIdentifier) {
        lock.lock()
        levels[id] = v
        pending.remove(id)
        lock.unlock()
    }

    /// Gated average power of the first audio track, in dBFS. Quiet gaps are
    /// left out so pauses don't make a clip look quieter than it sounds.
    static func measure(_ asset: AVAsset) -> Float? {
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let blockSize = 16384
        var blocks: [Double] = []
        var carry: [Float] = []
        var buffer: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let data = CMSampleBufferGetDataBuffer(sample) else { continue }
            let count = CMBlockBufferGetDataLength(data) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if buffer.count < count { buffer = [Float](repeating: 0, count: count) }
            let ok = buffer.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: count * 4,
                                           destination: raw.baseAddress!) == kCMBlockBufferNoErr
            }
            guard ok else { continue }
            carry.append(contentsOf: buffer[0..<count])
            var start = 0
            while carry.count - start >= blockSize {
                var sumSq: Float = 0
                carry.withUnsafeBufferPointer { p in
                    vDSP_svesq(p.baseAddress! + start, 1, &sumSq, vDSP_Length(blockSize))
                }
                blocks.append(Double(sumSq) / Double(blockSize))
                start += blockSize
            }
            carry.removeFirst(start)
        }
        guard reader.status == .completed || reader.status == .reading else { return nil }

        // Absolute gate at -50 dBFS, then a relative gate 10 dB under the mean.
        let loud = blocks.filter { $0 > 1e-5 }
        guard !loud.isEmpty else { return nil }
        let firstMean = loud.reduce(0, +) / Double(loud.count)
        let kept = loud.filter { $0 > firstMean * 0.1 }
        let mean = kept.isEmpty ? firstMean : kept.reduce(0, +) / Double(kept.count)
        return Float(10 * log10(mean))
    }
}

/// Per-clip volume over the timeline: (start seconds, end seconds, gain).
final class GainSchedule {
    let starts: [Double]
    let ends: [Double]
    let gains: [Float]
    fileprivate var sampleRate: Double = 44100
    fileprivate var isFloat = false
    fileprivate var current: Float = 1
    fileprivate var perFrame: UnsafeMutablePointer<Float>?
    fileprivate var capacity = 0

    init(_ entries: [(Double, Double, Float)]) {
        starts = entries.map { $0.0 }
        ends = entries.map { $0.1 }
        gains = entries.map { $0.2 }
        current = gains.first ?? 1
    }

    deinit { perFrame?.deallocate() }

    fileprivate func gain(at t: Double) -> Float {
        // Few clips, called once per audio block: a linear scan is fine.
        for i in 0..<starts.count where t >= starts[i] && t < ends[i] { return gains[i] }
        return 1
    }

    fileprivate func prepare(maxFrames: Int, format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44100
        isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        perFrame?.deallocate()
        capacity = max(maxFrames, 1)
        perFrame = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    }

    /// Applies the gain (smoothed so changes at clip joins don't click) and
    /// a gentle soft limiter so boosted clips never clip.
    fileprivate func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: CMTime) {
        guard isFloat, let perFrame, frames > 0, frames <= capacity else { return }
        let t0 = start.isNumeric ? start.seconds : 0
        for i in 0..<frames {
            let target = gain(at: t0 + Double(i) / sampleRate)
            current += (target - current) * 0.002
            perFrame[i] = current
        }
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            guard let data = buffer.mData else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            let channels = max(1, count / frames)
            for n in 0..<count {
                var x = samples[n] * perFrame[min(frames - 1, n / channels)]
                let a = abs(x)
                if a > 0.8 {
                    let shaped = 0.8 + 0.2 * tanhf((a - 0.8) / 0.2)
                    x = x < 0 ? -shaped : shaped
                }
                samples[n] = x
            }
        }
    }
}

enum LevelTap {
    private static func schedule(_ tap: MTAudioProcessingTap) -> GainSchedule {
        Unmanaged<GainSchedule>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    /// An audio tap that plays the clips' sound through the gain schedule.
    static func make(_ schedule: GainSchedule) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(schedule).toOpaque(),
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<GainSchedule>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, maxFrames, format in
                LevelTap.schedule(tap).prepare(maxFrames: Int(maxFrames), format: format.pointee)
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferList, numberFramesOut, flagsOut in
                var range = CMTimeRange()
                let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList,
                                                                flagsOut, &range, numberFramesOut)
                guard status == noErr else { return }
                LevelTap.schedule(tap).process(bufferList, frames: Int(numberFramesOut.pointee),
                                               start: range.start)
            })
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                             kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard err == noErr, let tap else {
            Unmanaged<GainSchedule>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        return tap
    }
}
