import Foundation

enum SPCSoundFont {
    struct Voice {
        let span: Range<Int>
        let pcm: [Int16]
    }

    /// Render on the sampler clock, then resample onto the native SPC export timeline.
    static func voices(_ arrangement: SoundFontArrangement, notes: [SPCVoiceNote], shifts: [Int:Int],
                       muteMask: UInt8, frames: Int, scratch: URL) throws -> [Voice] {
        guard !arrangement.groups.isEmpty else { return [] }
        let available = Set(notes.map(\.id))
        guard arrangement.validated(available: available, excluding: []),
              arrangement.groups.allSatisfy({ $0.root != nil }) else {
            throw PlaybackError(message: "A SoundFont swap no longer matches an SNES note")
        }
        var files: [UUID:URL] = [:]
        for bank in arrangement.banks {
            let file = scratch.appendingPathComponent(bank.id.uuidString + ".sf2")
            try bank.bytes.write(to: file, options: .atomic)
            files[bank.id] = file
        }
        let byID = Dictionary(uniqueKeysWithValues: arrangement.groups.flatMap { group in group.ids.map { ($0,group) } })
        var voices: [Voice] = [], budget = 0
        for channel in 0..<8 where muteMask & (1 << UInt8(channel)) == 0 {
            let lane = notes.filter { $0.voice == channel }.sorted { $0.start < $1.start }
            for (index,note) in lane.enumerated() {
                guard let group = byID[note.id], let root = group.root,
                      let url = files[group.preset.bankID] else { continue }
                try Task.checkCancellation()
                guard let first = note.pitch.first, first.rate > 0 else {
                    throw PlaybackError(message: "Choose SNES notes with a valid starting pitch")
                }
                let start = Int(note.start / 32), cap = index+1 < lane.count ? Int(lane[index+1].start / 32) : frames
                let end = min(Int((note.end + 31) / 32),cap,frames)
                guard end > start else { continue }
                let tail = min(max(0,min(cap,frames)-end),8_000)
                let gate44 = max(1,((end-start) * 441 + 319) / 320)
                let tail44 = (tail * 441 + 319) / 320
                budget += gate44 + tail44
                guard gate44 <= 44_100 * 20, budget <= SoundFontArrangement.maxFrames else {
                    throw PlaybackError(message: "Use a shorter SoundFont selection (up to 22 seconds of stored audio)")
                }
                func mapped(_ rate: Int) -> Double {
                    Double(root) + 12 * log2(Double(rate) / 4096) + Double(shifts[note.id] ?? 0)
                }
                let center = max(0,min(127,Int(mapped(first.rate).rounded())))
                var bends: [SoundFontSampler.Tune] = []
                for point in note.pitch where point.rate > 0 {
                    let frame = max(0,(Int(point.clock/32)-start) * 441 / 320)
                    guard frame < gate44 else { break }
                    let cents = Float(max(-2400,min(2400,(mapped(point.rate)-Double(center)) * 100)))
                    let tune = SoundFontSampler.Tune(frame: frame, cents: cents)
                    if bends.last?.frame == frame { bends[bends.count-1] = tune }
                    else if bends.last?.cents != cents { bends.append(tune) }
                }
                let native = try SoundFontSampler.render(bankURL: url, preset: group.preset.preset,
                                                         note: UInt8(center), gate: gate44, tail: tail44, tuning: bends)
                let total = end-start+tail
                var pcm = [Int16](repeating: 0, count: total * 2)
                for frame in 0..<total {
                    let phase = frame * 441
                    let a = min(native.count/2-1, phase/320), b = min(native.count/2-1,a+1)
                    let f = Double(phase % 320) / 320
                    let fade = min(1, Double(total-frame) / 160)
                    for side in 0..<2 {
                        let sample = Double(native[a*2+side])*(1-f) + Double(native[b*2+side])*f
                        pcm[frame*2+side] = Int16((sample*fade).rounded())
                    }
                }
                voices.append(.init(span: start..<(start+total), pcm: pcm))
            }
        }
        return voices
    }
}
