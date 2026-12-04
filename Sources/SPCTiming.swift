import Foundation

/// Frame-native edits on captures from the original DSP. No time stretching or MIDI resynthesis.
struct SPCTimingEdit: Codable, Equatable, Sendable {
    static let rate = 32_000
    static let maxFrames = rate * 60
    static let maxEdits = 8
    static let maxHold = rate / 2
    var offset = 0
    var trim = 0
    var isIdentity: Bool { offset == 0 && trim == 0 }
    var valid: Bool {
        (-Self.maxFrames...Self.maxFrames).contains(offset) && (-Self.maxFrames...Self.maxHold).contains(trim)
    }
    static func original(_ note: SPCVoiceNote, frames: Int) -> Range<Int> {
        let start = min(max(0,frames-1), Int(note.start / 32))
        let end = min(frames, max(start+1, Int((note.end+31) / 32)))
        return start..<end
    }
    func bounds(_ note: SPCVoiceNote, frames: Int) -> Range<Int> {
        let original = Self.original(note, frames: frames)
        let length = max(1, min(frames-original.lowerBound, original.count + trim))
        let start = min(max(0, frames - length), max(0, original.lowerBound + offset))
        return start ..< (start + length)
    }
    /// Sustain extension is limited to half a second, and edits stay inside the preview.
    func updated(_ note: SPCVoiceNote, frames: Int, move: Int = 0, resize: Int = 0) -> Self {
        let original = Self.original(note, frames: frames)
        let maxTail = min(Self.maxHold, frames - original.upperBound)
        let ticks = min(maxTail, max(1 - original.count, trim + resize))
        let count = original.count + ticks
        let dest = min(max(0, frames - count), max(0, original.lowerBound + offset + move))
        return Self(offset: dest - original.lowerBound, trim: ticks)
    }
}

enum SPCTimingMix {
    /// Subtract two native renders to capture a key-on's contribution, including the
    /// actual sample bank, pitch changes and early DSP tail, instead of faking it.
    /// This is an audio edit preview: echo/modulation that crosses edit boundaries can differ.
    static func render(source: Data, analysis: SPCAnalysis, shifts: [Int:Int], edits: [Int:SPCTimingEdit],
                       muteMask: UInt8, fmNote: SPCVoiceNote? = nil, fm: FMInstrument? = nil,
                       root: Int = 60) throws -> [Int16] {
        guard edits.count <= SPCTimingEdit.maxEdits,
              edits.allSatisfy({ (0..<100_000).contains($0.key) && $0.value.valid })
        else { throw PlaybackError(message: "Use at most eight valid SNES timing edits") }
        let editedIDs = Set(edits.filter { !$0.value.isIdentity }.keys)
        guard editedIDs.isEmpty || fmNote.map({ !editedIDs.contains($0.id) }) != false else {
            throw PlaybackError(message: "Clear the Genesis swap before retiming that same SNES note")
        }
        let notes = analysis.notes.filter { editedIDs.contains($0.id) }
        guard notes.count == editedIDs.count else { throw PlaybackError(message: "A saved timing edit no longer matches the detected notes") }
        let seconds = analysis.seconds
        let mix: [Int16]
        if let fmNote, let fm {
            mix = try FMSPCReplacement.preview(source: source, seconds: seconds, note: fmNote, shifts: shifts,
                                               muteMask: muteMask, instrument: fm, root: root, excluding: editedIDs)
        } else {
            mix = try SPCAnalysis.render(source, seconds: seconds, shifts: shifts, muteMask: muteMask, replace: editedIDs)
        }
        guard !notes.isEmpty else { return mix }
        let reference = try SPCAnalysis.render(source, seconds: seconds, shifts: shifts, muteMask: muteMask)
        let frames = mix.count / 2
        var accum = mix.map(Int32.init)
        for note in notes where muteMask & (1 << UInt8(note.voice)) == 0 {
            try Task.checkCancellation()
            guard let edit = edits[note.id] else { continue }
            let sourceSpan = SPCTimingEdit.original(note, frames: frames)
            let destination = edit.bounds(note, frames: frames)
            let nextSameVoice = analysis.notes.first { $0.voice == note.voice && $0.start >= note.end && $0.id != note.id }
            let cap = min(frames, nextSameVoice.map { Int($0.start / 32) } ?? frames)
            let tail = edit.trim == 0 ? max(0, min(2560, cap - sourceSpan.upperBound, frames - destination.upperBound)) : 0
            let length = destination.count + tail
            let captureEnd = sourceSpan.lowerBound + length
            let captureSeconds = Double(captureEnd) / 32000
            let capturingHold = edit.trim > 0 && length > sourceSpan.count
            let withNote: [Int16], without: [Int16]
            if capturingHold {
                withNote = try SPCAnalysis.render(source, seconds: captureSeconds, shifts: shifts, muteMask: muteMask, hold: note)
                without = try SPCAnalysis.render(source, seconds: captureSeconds, shifts: shifts, muteMask: muteMask,
                                                 hold: note, silenceHold: true)
            } else {
                withNote = reference
                without = try SPCAnalysis.render(source, seconds: captureSeconds, shifts: shifts,
                                                 muteMask: muteMask, replace: [note.id])
            }
            guard withNote.count >= captureEnd*2, without.count >= captureEnd*2
            else { throw PlaybackError(message: "SNES timing capture ended early") }
            for frame in 0..<length {
                let fade = min(1.0, Double(length - frame - 1) / Double(min(128, max(1,length/4))))
                for channel in 0..<2 {
                    let sourceIndex = (sourceSpan.lowerBound+frame)*2+channel
                    let outIndex = (destination.lowerBound+frame)*2+channel
                    let delta = Int32(withNote[sourceIndex]) - Int32(without[sourceIndex])
                    accum[outIndex] += Int32((Double(delta)*fade).rounded())
                }
            }
        }
        // Leave levels unchanged unless added notes would clip; then use one
        // constant gain on the mix, not a limiter.
        let peak = accum.reduce(Int32(0)) { max($0, abs($1)) }
        if peak <= Int16.max { return accum.map { Int16($0) } }
        let gain = Double(Int16.max) / Double(peak)
        return accum.map { Int16(clamping: Int((Double($0)*gain).rounded())) }
    }
}
