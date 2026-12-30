import Foundation
import AVFoundation
import MediaToolbox
import os

// MARK: - Real-Time 10-Band Biquad Parametric Equalizer for AVPlayerItem

public final class EqualizerParameters: @unchecked Sendable {
    public static let shared = EqualizerParameters()

    private var lock = os_unfair_lock_s()
    private var _enabled: Bool = false
    private var _preampDB: Float = 0.0
    private var _gainsDB: [Float] = Array(repeating: 0.0, count: 10)
    private var _generation: UInt64 = 0

    public func update(enabled: Bool, preampDB: Float, gainsDB: [Float]) {
        os_unfair_lock_lock(&lock)
        _enabled = enabled
        _preampDB = max(-12, min(12, preampDB))
        if gainsDB.count == 10 {
            _gainsDB = gainsDB.map { max(-12, min(12, $0)) }
        }
        _generation &+= 1
        os_unfair_lock_unlock(&lock)
    }

    public func snapshot() -> (enabled: Bool, preampDB: Float, gainsDB: [Float], generation: UInt64) {
        os_unfair_lock_lock(&lock)
        let result = (_enabled, _preampDB, _gainsDB, _generation)
        os_unfair_lock_unlock(&lock)
        return result
    }
}

private struct BiquadSection {
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0

    // Direct Form II Transposed state per channel (up to 8 channels)
    var z1: [Float] = Array(repeating: 0, count: 8)
    var z2: [Float] = Array(repeating: 0, count: 8)

    mutating func configurePeaking(frequency: Float, sampleRate: Float, q: Float, gainDB: Float) {
        if abs(gainDB) < 0.05 || frequency >= sampleRate * 0.48 {
            b0 = 1; b1 = 0; b2 = 0; a1 = 0; a2 = 0
            return
        }
        let a = powf(10.0, gainDB / 40.0)
        let w0 = 2.0 * Float.pi * frequency / sampleRate
        let cosW0 = cosf(w0)
        let sinW0 = sinf(w0)
        let alpha = sinW0 / (2.0 * q)

        let rawB0 = 1.0 + alpha * a
        let rawB1 = -2.0 * cosW0
        let rawB2 = 1.0 - alpha * a
        let rawA0 = 1.0 + alpha / a
        let rawA1 = -2.0 * cosW0
        let rawA2 = 1.0 - alpha / a

        let invA0 = 1.0 / rawA0
        b0 = rawB0 * invA0
        b1 = rawB1 * invA0
        b2 = rawB2 * invA0
        a1 = rawA1 * invA0
        a2 = rawA2 * invA0
    }

    mutating func resetState() {
        for i in 0..<z1.count { z1[i] = 0; z2[i] = 0 }
    }
}

private final class EQTapContext {
    var sampleRate: Float = 44100.0
    var isFloat: Bool = true
    var isNonInterleaved: Bool = true
    var channels: Int = 2
    var lastGeneration: UInt64 = UInt64.max
    var enabled: Bool = false
    var preampLinear: Float = 1.0
    var sections: [BiquadSection] = Array(repeating: BiquadSection(), count: 10)

    func syncParametersIfNeeded() {
        let snap = EqualizerParameters.shared.snapshot()
        guard snap.generation != lastGeneration else { return }
        lastGeneration = snap.generation
        enabled = snap.enabled
        preampLinear = powf(10.0, snap.preampDB / 20.0)
        for i in 0..<10 {
            sections[i].configurePeaking(
                frequency: EQPreset.frequencies[i],
                sampleRate: sampleRate,
                q: 1.41,
                gainDB: snap.gainsDB[i]
            )
        }
    }

    func processChannel(_ ptr: UnsafeMutablePointer<Float>, count: Int, channelIndex: Int) {
        let ch = min(channelIndex, 7)
        let preamp = preampLinear
        for i in 0..<count {
            var x = ptr[i] * preamp
            for s in 0..<10 {
                let sec = sections[s]
                let y = sec.b0 * x + sec.z1[ch]
                sections[s].z1[ch] = sec.b1 * x - sec.a1 * y + sec.z2[ch]
                sections[s].z2[ch] = sec.b2 * x - sec.a2 * y
                x = y
            }
            // Gentle soft-clip limiter to prevent digital clipping on heavy bass boosts
            if x > 0.98 { x = 0.98 + 0.02 * tanhf((x - 0.98) * 10.0) }
            else if x < -0.98 { x = -0.98 + 0.02 * tanhf((x + 0.98) * 10.0) }
            ptr[i] = x
        }
    }
}

public enum EqualizerAudioMixBuilder {
    public static func makeAudioMix(for asset: AVAsset) async -> AVAudioMix? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let audioTrack = tracks.first else {
            return nil
        }

        let context = EQTapContext()
        let unmanaged = Unmanaged.passRetained(context)

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: unmanaged.toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let ptr = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<EQTapContext>.fromOpaque(ptr).release()
            },
            prepare: { tap, _, processingFormat in
                let ptr = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<EQTapContext>.fromOpaque(ptr).takeUnretainedValue()
                let asbd = processingFormat.pointee
                ctx.sampleRate = Float(asbd.mSampleRate > 0 ? asbd.mSampleRate : 44100.0)
                ctx.channels = max(1, Int(asbd.mChannelsPerFrame))
                ctx.isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                ctx.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
                ctx.lastGeneration = UInt64.max
                for i in 0..<10 { ctx.sections[i].resetState() }
            },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut
                )
                guard status == noErr else { return }

                let ptr = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<EQTapContext>.fromOpaque(ptr).takeUnretainedValue()
                ctx.syncParametersIfNeeded()
                guard ctx.enabled, ctx.isFloat else { return }

                let frameCount = Int(numberFramesOut.pointee)
                guard frameCount > 0 else { return }
                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)

                if ctx.isNonInterleaved {
                    for (chIdx, buffer) in abl.enumerated() {
                        guard let raw = buffer.mData else { continue }
                        let samples = raw.assumingMemoryBound(to: Float.self)
                        ctx.processChannel(samples, count: frameCount, channelIndex: chIdx)
                    }
                } else if let buffer = abl.first, let raw = buffer.mData {
                    // Interleaved fallback: deinterleave on stack-free loop per channel
                    let samples = raw.assumingMemoryBound(to: Float.self)
                    let chCount = max(1, Int(buffer.mNumberChannels))
                    let preamp = ctx.preampLinear
                    for f in 0..<frameCount {
                        for ch in 0..<min(chCount, 8) {
                            let idx = f * chCount + ch
                            var x = samples[idx] * preamp
                            for s in 0..<10 {
                                let sec = ctx.sections[s]
                                let y = sec.b0 * x + sec.z1[ch]
                                ctx.sections[s].z1[ch] = sec.b1 * x - sec.a1 * y + sec.z2[ch]
                                ctx.sections[s].z2[ch] = sec.b2 * x - sec.a2 * y
                                x = y
                            }
                            samples[idx] = max(-0.99, min(0.99, x))
                        }
                    }
                }
            }
        )

        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard err == noErr, let createdTap = tap else {
            unmanaged.release()
            return nil
        }

        let inputParams = AVMutableAudioMixInputParameters(track: audioTrack)
        inputParams.audioTapProcessor = createdTap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [inputParams]
        return mix
    }
}
