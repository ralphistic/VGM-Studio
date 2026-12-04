import Foundation

/// Non-destructive shaping of a hardware-decoded SNES sample.
struct BRRShape: Codable, Equatable, Sendable {
    var startBlock: Int
    var endBlock: Int
    var attackMS = 0
    var decayMS = 0
    var sustainPercent = 100
    var releaseMS = 0

    func valid(blocks: Int) -> Bool {
        startBlock >= 0 && endBlock > startBlock && endBlock <= blocks
            && (0...500).contains(attackMS) && (0...500).contains(decayMS)
            && (0...100).contains(sustainPercent) && (0...500).contains(releaseMS)
    }

    func heldGain(at frame: Int) -> Double {
        let attack = attackMS * 32, decay = decayMS * 32
        let sustain = Double(sustainPercent) / 100
        if frame < attack { return Double(frame) / Double(attack) }
        if frame < attack + decay {
            return 1 - (1 - sustain) * Double(frame - attack) / Double(decay)
        }
        return sustain
    }

    func gain(at frame: Int, noteOff: Int) -> Double {
        guard frame >= noteOff else { return heldGain(at: frame) }
        let release = releaseMS * 32
        guard release > 0 else { return 0 }
        return heldGain(at: noteOff) * max(0, 1 - Double(frame - noteOff) / Double(release))
    }
}

/// Stored raw BRR assets are shared across SNES and Genesis views.
struct BRRInstrument: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var brr: Data
    var loopByteOffset: Int?
    var root = 60
    var shape: BRRShape?

    var editableShape: BRRShape { shape ?? .init(startBlock: 0, endBlock: brr.count / 9) }

    /// Keep the selected native blocks. If a trim removes the loop, play once.
    func selectedSample() -> (bytes: Data, loop: Int?) {
        guard let shape else { return (brr, loopByteOffset) }
        let start = shape.startBlock * 9, end = shape.endBlock * 9
        if start == 0 && end == brr.count { return (brr, loopByteOffset) }
        let loop = loopByteOffset.flatMap { (start..<end).contains($0) ? $0 - start : nil }
        var bytes = Data(brr[start..<end])
        for index in stride(from: 0, to: bytes.count, by: 9) { bytes[index] &= 0xfc }
        bytes[bytes.count - 9] |= loop == nil ? 1 : 3
        return (bytes, loop)
    }

    var valid: Bool {
        brr.count >= 9 && brr.count <= 0xef00 && brr.count.isMultiple(of: 9)
            && (0...127).contains(root)
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (shape?.valid(blocks: brr.count / 9) ?? true)
            && (brr[brr.count - 9] & 1) != 0
            && (loopByteOffset.map { $0 >= 0 && $0 < brr.count && $0.isMultiple(of: 9) } ?? ((brr[brr.count - 9] & 2) == 0))
    }

    static func library(_ data: Data) -> [Self] {
        ((try? JSONDecoder().decode([Self].self, from: data)) ?? []).filter(\.valid)
    }

    /// Build a tiny SPC snapshot so the emulated DSP performs BRR filtering,
    /// Gaussian interpolation and continuous loop history instead of a PCM approximation.
    func voice(midi: Double, duration: Double, releaseLimit: Double = 0.5) throws -> [Int16] {
        guard valid, midi.isFinite, duration.isFinite, duration > 0,
              releaseLimit.isFinite, releaseLimit >= 0 else {
            throw PlaybackError(message: "Invalid BRR instrument or note")
        }
        var spc = [UInt8](repeating: 0, count: 0x10200)
        spc.replaceSubrange(0..<35, with: Array("SNES-SPC700 Sound File Data v0.30".utf8) + [0x1a,0x1a])
        spc[0x24] = 30; spc[0x26] = 2
        spc.replaceSubrange(0x300..<0x308, with: [0x8f,0x4c,0xf2,0x8f,1,0xf3,0x2f,0xfe])
        let rate = max(1, Int(min(0x3fff, (4096.0 * pow(2, (midi - Double(root))/12)).rounded())))
        spc[0x10100] = 100; spc[0x10101] = 100
        spc[0x10102] = UInt8(truncatingIfNeeded: rate); spc[0x10103] = UInt8(rate >> 8)
        spc[0x10107] = 127  // direct GAIN; pitch and loop are from the original sample
        spc[0x1010c] = 100; spc[0x1011c] = 100; spc[0x1015d] = 0x04
        let sample = selectedSample()
        let start = 0x1000, loop = start + (sample.loop ?? 0)
        spc.replaceSubrange(0x500..<0x504, with: [0,0x10,UInt8(truncatingIfNeeded: loop),UInt8(loop >> 8)])
        spc.replaceSubrange(0x1100..<(0x1100 + sample.bytes.count), with: sample.bytes)
        guard let shape else { return try SPCAnalysis.render(Data(spc), seconds: duration, shifts: [:]) }
        // Quantize the gate and tail separately so floating-point sums cannot add a frame.
        let end = max(1, Int((min(60, duration) * 32_000).rounded()))
        let tail = min(shape.releaseMS * 32, Int((min(0.5, releaseLimit) * 32_000).rounded()))
        let total = min(1_920_000, end + tail)
        var pcm = try SPCAnalysis.render(Data(spc), seconds: Double(total) / 32_000, shifts: [:])
        if pcm.count > total * 2 { pcm.removeLast(pcm.count - total * 2) }
        for frame in 0..<(pcm.count / 2) {
            let gain = shape.gain(at: frame, noteOff: end)
            pcm[frame * 2] = Int16((Double(pcm[frame * 2]) * gain).rounded())
            pcm[frame * 2 + 1] = Int16((Double(pcm[frame * 2 + 1]) * gain).rounded())
        }
        return pcm
    }
}

struct BRRMixClip: Sendable {
    let start: Int
    let frames: Int
    let pcm: [Int16]
    var sampleRate: Int = 32_000

    static func replacements(_ groups: [StudioBRRAssignment], notes: [FMNote], muteMask: Int32) throws -> [Self] {
        var releaseByNote: [Int:Int] = [:]
        for group in groups {
            let frames = (group.instrument.shape?.releaseMS ?? 0) * 441 / 10
            for id in group.ids { releaseByNote[id] = max(releaseByNote[id] ?? 0, frames) }
        }
        var frames = 0
        for note in notes where releaseByNote[note.id] != nil && (0..<6).contains(note.channel) && muteMask & (1 << note.channel) == 0 {
            frames += max(0, note.end - note.start + note.resize) + (releaseByNote[note.id] ?? 0)
            if frames > 4_410_000 { throw PlaybackError(message: "Use shorter Genesis swap phrases") }
        }
        var result: [Self] = []
        for group in groups {
            try Task.checkCancellation()
            result += try replacement(group.instrument, notes: notes, ids: group.ids, muteMask: muteMask)
        }
        return result
    }

    static func replacement(_ instrument: BRRInstrument, notes: [FMNote], ids: Set<Int>, muteMask: Int32) throws -> [Self] {
        var clips: [Self] = [], budget = 0
        for voice in 0..<6 where muteMask & (1 << voice) == 0 {
            let lane = notes.filter { $0.channel == voice }.sorted {
                let a = $0.start+$0.offset, b = $1.start+$1.offset
                return a == b ? $0.id < $1.id : a < b
            }
            for (i, note) in lane.enumerated() where ids.contains(note.id) {
                let start = max(0, note.start + note.offset)
                let next = i + 1 < lane.count ? lane[i+1].start + lane[i+1].offset : StudioTimeline.maxFrames
                let end = min(next, min(StudioTimeline.maxFrames, note.end + note.offset + note.resize))
                let count = end - start
                guard count > 0 else { continue }
                let tail = min(max(0, next - end), max(0, StudioTimeline.maxFrames - end),
                               (instrument.shape?.releaseMS ?? 0) * 441 / 10)
                budget += count + tail
                guard clips.count < 512, budget <= 4_410_000 else {
                    throw PlaybackError(message: "Select a shorter phrase for BRR replacement preview")
                }
                let pcm = try instrument.voice(midi: note.pitch + Double(note.shift),
                                               duration: Double(count) / 44_100, releaseLimit: Double(tail) / 44_100)
                clips.append(.init(start: start, frames: count + tail, pcm: pcm))
            }
        }
        return clips
    }

    static func mix(_ clips: [Self], at first: Int, count: Int, into samples: inout [Int16]) {
        for clip in clips {
            let lower = max(first, clip.start), upper = min(first + count, clip.start + clip.frames)
            guard upper > lower else { continue }
            for frame in lower..<upper {
                let local = frame - clip.start, scaled = local * clip.sampleRate
                let a = min(clip.pcm.count / 2 - 1, scaled / 44100)
                let b = min(clip.pcm.count / 2 - 1, a + 1)
                let fraction = Double(scaled % 44100) / 44100
                let fade = min(1, Double(clip.frames - local) / 220.0)
                for side in 0..<2 {
                    let v = Double(clip.pcm[a*2+side]) * (1 - fraction) + Double(clip.pcm[b*2+side]) * fraction
                    let i = (frame-first) * 2 + side
                    samples[i] = Int16(clamping: Int(samples[i]) + Int((v * fade * 0.5).rounded()))
                }
            }
        }
    }
}
