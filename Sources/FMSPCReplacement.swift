import Foundation

enum FMSPCReplacement {
    static func preview(source: Data, seconds: Double, note: SPCVoiceNote, shifts: [Int:Int],
                        muteMask: UInt8, instrument: FMInstrument, root: Int, excluding: Set<Int> = []) throws -> [Int16] {
        guard instrument.valid, (0...127).contains(root), let first = note.pitch.first, first.rate > 0,
              muteMask & (1 << UInt8(note.voice)) == 0 else {
            throw PlaybackError(message: "Choose an audible SNES note and a valid Genesis instrument")
        }
        let frames = Int((note.end - note.start) / 32)
        guard frames > 0 else { throw PlaybackError(message: "Selected note has no audible duration") }
        let pitch = Double(root) + 12 * log2(Double(first.rate) / 4096) + Double(shifts[note.id] ?? 0)
        let nativeTicks = max(1, Int(Double(frames) / 32000 * 44100))
        let patchNote = FMNote(id: 0, channel: 0, start: 0, end: nativeTicks, pitch: pitch, patch: instrument.patch)
        let score = FMScore(notes: [patchNote], clock: 7_670_453, duration: nativeTicks)
        let commands = try score.audition(channel: 0, edited: [patchNote])
        let pitched = try renderGMEPCM(commands, rate: 32000, frames: frames)
        var mix = try SPCAnalysis.render(source, seconds: seconds, shifts: shifts, muteMask: muteMask, replace: excluding.union([note.id]))
        let start = Int(note.start / 32)
        let copy = min(frames, max(0, mix.count / 2 - start))
        for frame in 0..<copy {
            let fade = min(1, Double(copy - frame) / 160)
            for channel in 0..<2 {
                let index = (start + frame)*2+channel
                mix[index] = Int16(clamping: Int(mix[index]) + Int((Double(pitched[frame*2+channel])*fade*0.7).rounded()))
            }
        }
        return mix
    }
}
