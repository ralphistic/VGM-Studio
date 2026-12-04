import Foundation

enum FMSPCReplacement {
    static func preview(source: Data, seconds: Double, note: SPCVoiceNote, shifts: [Int:Int],
                        muteMask: UInt8, instrument: FMInstrument, root: Int, excluding: Set<Int> = []) throws -> [Int16] {
        try mix(source: source, seconds: seconds, notes: [note], shifts: shifts, muteMask: muteMask,
                groups: [.init(ids: [note.id], instrument: instrument, root: root)], excluding: excluding)
    }

    static func mix(source: Data, seconds: Double, notes: [SPCVoiceNote], shifts: [Int:Int], muteMask: UInt8,
                    groups: [StudioFMGroup], excluding: Set<Int> = []) throws -> [Int16] {
        guard let assigned = StudioFMGroup.checkedIDs(groups), assigned.isDisjoint(with: excluding)
        else { throw PlaybackError(message: "Invalid or overlapping Genesis swap groups") }
        let programs = try Self.programs(notes: notes, shifts: shifts, muteMask: muteMask, groups: groups, limit: Int(seconds*32000))
        let base = try SPCAnalysis.render(source, seconds: seconds, shifts: shifts, muteMask: muteMask,
                                          replace: assigned.union(excluding))
        guard !programs.isEmpty else { return base }
        var output = base.map(Int32.init)
        let limit = base.count / 2
        for program in programs {
            let layer = try renderGMEPCM(program.commands, rate: 32000, frames: limit)
            for span in program.spans {
                let end = min(limit, span.upperBound)
                guard end > span.lowerBound else { continue }
                for frame in span.lowerBound..<end {
                    let fade = min(1, Double(end - frame) / 160)
                    for side in 0..<2 {
                        let i = frame*2+side
                        output[i] += Int32((Double(layer[i])*fade*0.7).rounded())
                    }
                }
            }
        }
        let peak = output.reduce(Int32(0)) { max($0, abs($1)) }
        if peak <= Int16.max { return output.map { Int16($0) } }
        let gain = Double(Int16.max)/Double(peak)
        return output.map { Int16(clamping: Int((Double($0)*gain).rounded())) }
    }
    struct FMVoiceProgram {
        let commands: Data
        let spans: [Range<Int>]
    }

    static func programs(notes: [SPCVoiceNote], shifts: [Int:Int], muteMask: UInt8, groups: [StudioFMGroup],
                         limit: Int) throws -> [FMVoiceProgram] {
        guard let assigned = StudioFMGroup.checkedIDs(groups) else { throw PlaybackError(message: "Invalid Genesis swap groups") }
        let target = notes.filter { assigned.contains($0.id) }
        guard target.count == assigned.count else { throw PlaybackError(message: "A Genesis swap no longer matches an SNES note") }
        guard target.allSatisfy({ ($0.pitch.first?.rate ?? 0) > 0 })
        else { throw PlaybackError(message: "Choose SNES notes with a valid starting pitch") }
        var result: [FMVoiceProgram] = []
        var patches: [Int:StudioFMGroup] = [:]
        for group in groups { for id in group.ids { patches[id] = group } }
        // One chip-render pass per voice. Note intervals stay on the original
        // DSP clock; each note carries its own patch and sample-root tuning.
        for voice in 0..<8 where muteMask & (1 << UInt8(voice)) == 0 {
            let lane = target.filter { $0.voice == voice }
            guard !lane.isEmpty else { continue }
            var bends: [Int:[FMScore.PitchPoint]] = [:]
            let fmNotes: [FMNote] = lane.compactMap { note in
                guard let patch = patches[note.id], let point = note.pitch.first else { return nil }
                let start = Int(note.start * 44100 / 1_024_000)
                let end = max(start + 1, Int(note.end * 44100 / 1_024_000))
                func mapped(_ rate: Int) -> Double {
                    Double(patch.root) + 12 * log2(Double(rate) / 4096) + Double(shifts[note.id] ?? 0)
                }
                let pitch = mapped(point.rate)
                // Paired SPC pitch bytes can arrive separately in the same DSP
                // frame; use the final rate for that frame, not a transient byte.
                var points: [FMScore.PitchPoint] = []
                for next in note.pitch.dropFirst() where next.rate > 0 {
                    let tick = Int((next.clock/32)*32*44100/1_024_000)
                    let value = FMScore.PitchPoint(tick: tick, pitch: mapped(next.rate))
                    if points.last?.tick == tick { points[points.count-1] = value }
                    else { points.append(value) }
                }
                bends[note.id] = points
                return FMNote(id: note.id, channel: 0, start: start, end: end, pitch: pitch, patch: patch.instrument.patch)
            }
            try Task.checkCancellation()
            let song = FMScore(notes: fmNotes, clock: 7_670_453, duration: Int(Double(limit) * 44100 / 32000))
            let commands = try song.audition(channel: 0, edited: fmNotes, bends: bends)
            let spans = lane.compactMap { note -> Range<Int>? in
                let start = Int(note.start / 32), end = min(limit, Int((note.end+31) / 32))
                return end > start ? start..<end : nil
            }.sorted { $0.lowerBound < $1.lowerBound }
            result.append(FMVoiceProgram(commands: commands, spans: spans))
        }
        return result
    }

}
