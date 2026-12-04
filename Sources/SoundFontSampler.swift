import AVFoundation
import Foundation

/// Offline rendering shared by preset audition and arrangement overlays.
enum SoundFontSampler {
    static let sampleRate = 44_100
    struct Tune: Sendable {
        let frame: Int
        let cents: Float
    }

    static func render(bankURL: URL, preset: SoundFontPreset, note: UInt8, gate: Int,
                       tail: Int = 11_025, velocity: UInt8 = 100, tuning: [Tune] = []) throws -> [Int16] {
        guard preset.valid, note < 128, velocity > 0, velocity < 128,
              (1...(sampleRate * 20)).contains(gate), (0...sampleRate).contains(tail),
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)
        else { throw PlaybackError(message: "Invalid SoundFont note or duration") }

        let engine = AVAudioEngine(), sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: format)
        let percussion = preset.bank == 128
        try sampler.loadSoundBankInstrument(at: bankURL, program: preset.program,
                                            bankMSB: percussion ? 0x78 : 0x79,
                                            bankLSB: percussion ? 0 : UInt8(preset.bank))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        try engine.start()
        defer {
            engine.stop()
            engine.disableManualRenderingMode()
        }

        var pcm: [Int16] = []
        pcm.reserveCapacity((gate + tail) * 2)
        func renderFrames(_ count: Int) throws {
            var pending = count
            var stalls = 0
            while pending > 0 {
                try Task.checkCancellation()
                let request = AVAudioFrameCount(min(pending, 1024))
                let status = try engine.renderOffline(request, to: buffer)
                let produced = Int(buffer.frameLength)
                if status == .success, produced > 0, produced <= pending, let samples = buffer.floatChannelData {
                    for i in 0..<produced {
                        for channel in 0..<2 {
                            let sample = samples[channel][i]
                            let safe = sample.isFinite ? max(-1, min(1, sample)) : 0
                            pcm.append(Int16((safe * 32_767).rounded()))
                        }
                    }
                    pending -= produced
                    stalls = 0
                } else if status == .cannotDoInCurrentContext && stalls < 8 {
                    stalls += 1
                } else {
                    throw PlaybackError(message: "Could not render this SoundFont preset")
                }
            }
        }
        var cursor = 0
        let changes = tuning.filter { (0..<gate).contains($0.frame) && $0.cents.isFinite }
        sampler.globalTuning = changes.first?.frame == 0 ? changes[0].cents : 0
        sampler.startNote(note, withVelocity: velocity, onChannel: 0)
        for change in changes where change.frame >= cursor {
            try renderFrames(change.frame - cursor)
            sampler.globalTuning = change.cents
            cursor = change.frame
        }
        try renderFrames(gate - cursor)
        sampler.stopNote(note, onChannel: 0)
        try renderFrames(tail)
        return pcm
    }
}
