import Foundation

/// Stored raw BRR assets are shared across SNES and Genesis views.
struct BRRInstrument: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var brr: Data
    var loopByteOffset: Int?
    var root = 60

    var valid: Bool {
        brr.count >= 9 && brr.count <= 0xef00 && brr.count.isMultiple(of: 9)
            && (0...127).contains(root)
            && (brr[brr.count - 9] & 1) != 0
            && (loopByteOffset.map { $0 >= 0 && $0 < brr.count && $0.isMultiple(of: 9) } ?? ((brr[brr.count - 9] & 2) == 0))
    }

    static func library(_ data: Data) -> [Self] {
        ((try? JSONDecoder().decode([Self].self, from: data)) ?? []).filter(\.valid)
    }

    /// Build a tiny SPC snapshot so the emulated DSP performs BRR filtering,
    /// Gaussian interpolation and continuous loop history instead of a PCM approximation.
    func voice(midi: Double, duration: Double) throws -> [Int16] {
        guard valid, midi.isFinite, duration.isFinite, duration > 0 else {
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
        let start = 0x1000, loop = start + (loopByteOffset ?? 0)
        spc.replaceSubrange(0x500..<0x504, with: [0,0x10,UInt8(truncatingIfNeeded: loop),UInt8(loop >> 8)])
        spc.replaceSubrange(0x1100..<(0x1100 + brr.count), with: brr)
        return try SPCAnalysis.render(Data(spc), seconds: duration, shifts: [:])
    }
}

struct BRRMixClip: Sendable {
    let start: Int
    let frames: Int
    let pcm: [Int16]

    static func replacements(_ groups: [StudioBRRAssignment], notes: [FMNote], muteMask: Int32) throws -> [Self] {
        let replaced = groups.reduce(into: Set<Int>()) { $0.formUnion($1.ids) }
        var frames = 0
        for note in notes where replaced.contains(note.id) && (0..<6).contains(note.channel) && muteMask & (1 << note.channel) == 0 {
            frames += max(0, note.end - note.start + note.resize)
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
                budget += count
                guard clips.count < 512, budget <= 4_410_000 else {
                    throw PlaybackError(message: "Select a shorter phrase for BRR replacement preview")
                }
                let pcm = try instrument.voice(midi: note.pitch + Double(note.shift), duration: Double(count) / 44100)
                clips.append(.init(start: start, frames: count, pcm: pcm))
            }
        }
        return clips
    }

    static func mix(_ clips: [Self], at first: Int, count: Int, into samples: inout [Int16]) {
        for clip in clips {
            let lower = max(first, clip.start), upper = min(first + count, clip.start + clip.frames)
            guard upper > lower else { continue }
            for frame in lower..<upper {
                let local = frame - clip.start, scaled = local * 32000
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
