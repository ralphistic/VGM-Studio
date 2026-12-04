import Foundation

/// Keeps PCM on disk. Native, FM and timing passes all use small fixed render buffers.
enum SPCStreamingExport {
    private struct Layer {
        let file: FileHandle
        let origin: Int
        let spans: [Range<Int>]
        let sampleBytes: Int
        let fm: Bool

        func add(to samples: inout [Int32], start: Int) throws {
            let end = start + samples.count / 2
            for span in spans where span.upperBound > start && span.lowerBound < end {
                let a = max(start,span.lowerBound), b = min(end,span.upperBound)
                try file.seek(toOffset: UInt64((a-origin)*2*sampleBytes))
                let bytes = try SPCStreamingExport.exact(file, count: (b-a)*2*sampleBytes)
                bytes.withUnsafeBytes { raw in
                    for frame in a..<b {
                        let gain = fm ? min(1, Double(span.upperBound-frame)/160)*0.7 : 1
                        for side in 0..<2 {
                            let index = ((frame-a)*2+side)*sampleBytes
                            let value: Int32
                            if sampleBytes == 4 {
                                value = Int32(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: Int32.self))
                            } else {
                                let rawValue = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: Int16.self))
                                value = Int32((Double(rawValue)*gain).rounded())
                            }
                            samples[(frame-start)*2+side] += value
                        }
                    }
                }
            }
        }
    }

    private static func exact(_ file: FileHandle, count: Int) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let next = try file.read(upToCount: count - bytes.count), !next.isEmpty
            else { throw PlaybackError(message: "Incomplete SNES audio buffer") }
            bytes.append(next)
        }
        return bytes
    }

    private static func writer(_ url: URL) throws -> FileHandle {
        try Data().write(to: url)
        return try FileHandle(forWritingTo: url)
    }

    private static func header(frames: Int) -> Data {
        var wav = Data("RIFF".utf8)
        appendLE(UInt32(36+frames*4), to: &wav)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16), to: &wav)
        appendLE(UInt16(1), to: &wav)
        appendLE(UInt16(2), to: &wav)
        appendLE(UInt32(32000), to: &wav)
        appendLE(UInt32(128000), to: &wav)
        appendLE(UInt16(4), to: &wav)
        appendLE(UInt16(16), to: &wav)
        wav.append(contentsOf: "data".utf8)
        appendLE(UInt32(frames*4), to: &wav)
        return wav
    }

    static func render(_ source: Data, profile: SPCPlaybackProfile, to out: URL,
                       analysis: SPCAnalysis? = nil, shifts: [Int:Int] = [:], timing: [Int:SPCTimingEdit] = [:],
                       muteMask: UInt8 = 0, swaps: [StudioFMGroup] = [], soundFont: SoundFontArrangement = .init()) throws -> RenderResult {
        guard profile.frames > 0, profile.frames <= SPCAnalysis.maxFrames, profile.musicFrames >= 0,
              profile.fadeFrames >= 0, timing.count <= SPCTimingEdit.maxEdits,
              timing.allSatisfy({ (0..<100_000).contains($0.key) && $0.value.valid }),
              let swapped = StudioFMGroup.checkedIDs(swaps)
        else { throw PlaybackError(message: "Invalid SNES render settings") }
        let changed = Set(timing.filter { !$0.value.isIdentity }.keys)
        guard changed.isDisjoint(with: swapped.union(soundFont.ids)),
              swapped.isDisjoint(with: soundFont.ids) else {
            throw PlaybackError(message: "Clear conflicting instrument swaps or timing edits on the same SNES note")
        }
        let notes: [SPCVoiceNote]
        if changed.isEmpty && swapped.isEmpty && soundFont.groups.isEmpty { notes = [] }
        else if let analysis { notes = analysis.notes }
        else { notes = try SPCAnalysis.analyze(source, seconds: profile.seconds).notes }
        let edited = notes.filter { changed.contains($0.id) }
        guard changed.count == edited.count else { throw PlaybackError(message: "A timing edit no longer matches an SNES note") }
        let scratch = out.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent("finished.wav")
        var layers: [Layer] = []
        defer { for layer in layers { try? layer.file.close() } }

        let programs = try FMSPCReplacement.programs(notes: notes, shifts: shifts, muteMask: muteMask, groups: swaps, limit: profile.frames)
        for (index, program) in programs.enumerated() {
            guard let last = program.spans.last else { continue }
            let path = scratch.appendingPathComponent("fm-\(index)")
            let file = try writer(path)
            do {
                defer { try? file.close() }
                try renderGMEBlocks(program.commands, rate: 32000, frames: last.upperBound) { _, pcm in
                    try file.write(contentsOf: Data(buffer: pcm))
                }
            }
            layers.append(Layer(file: try FileHandle(forReadingFrom: path), origin: 0, spans: program.spans, sampleBytes: 2, fm: true))
        }

        let sfLayers = try SPCSoundFont.voices(soundFont, notes: notes, shifts: shifts, muteMask: muteMask,
                                               frames: profile.frames, scratch: scratch)
        for (index, voice) in sfLayers.enumerated() {
            let path = scratch.appendingPathComponent("sf2-\(index)")
            try voice.pcm.withUnsafeBytes { try Data($0).write(to: path) }
            layers.append(Layer(file: try FileHandle(forReadingFrom: path), origin: voice.span.lowerBound,
                                spans: [voice.span], sampleBytes: 2, fm: true))
        }

        for note in edited where muteMask & (1 << UInt8(note.voice)) == 0 {
            try Task.checkCancellation()
            guard let edit = timing[note.id] else { continue }
            let original = SPCTimingEdit.original(note, frames: profile.frames)
            let dest = edit.bounds(note, frames: profile.frames)
            let next = notes.first { $0.voice == note.voice && $0.start >= note.end && $0.id != note.id }
            let cap = min(profile.frames, next.map { Int($0.start/32) } ?? profile.frames)
            let tail = edit.trim == 0 ? max(0,min(2560,cap-original.upperBound,profile.frames-dest.upperBound)) : 0
            let count = dest.count + tail
            let input = original.lowerBound..<(original.lowerBound+count)
            let hold = edit.trim > 0 && count > original.count ? note : nil
            let beforeURL = scratch.appendingPathComponent("before-\(note.id)")
            do {
                let before = try writer(beforeURL)
                defer { try? before.close() }
                try SPCAnalysis.stream(source, frames: input, shifts: shifts, muteMask: muteMask, hold: hold) { _, pcm in
                    try before.write(contentsOf: Data(buffer: pcm))
                }
            }
            let path = scratch.appendingPathComponent("delta-\(note.id)")
            do {
                let read = try FileHandle(forReadingFrom: beforeURL)
                defer { try? read.close() }
                let write = try writer(path)
                defer { try? write.close() }
                try SPCAnalysis.stream(source, frames: input, shifts: shifts, muteMask: muteMask,
                                       replace: hold == nil ? [note.id] : [], hold: hold, silenceHold: hold != nil) { first, pcm in
                    let prior = try exact(read, count: pcm.count*2)
                    let delta: [Int32] = prior.withUnsafeBytes { raw in
                        (0..<pcm.count).map { index in
                            let origin = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index*2, as: Int16.self))
                            let local = first - input.lowerBound + index/2
                            let fade = min(1,Double(count-local-1)/Double(min(128,max(1,count/4))))
                            return Int32((Double(Int(origin)-Int(pcm[index]))*fade).rounded())
                        }
                    }
                    try delta.withUnsafeBufferPointer { try write.write(contentsOf: Data(buffer: $0)) }
                }
            }
            try FileManager.default.removeItem(at: beforeURL)
            let span = dest.lowerBound..<(dest.lowerBound+count)
            layers.append(Layer(file: try FileHandle(forReadingFrom: path), origin: dest.lowerBound, spans: [span], sampleBytes: 4, fm: false))
        }

        let file = try writer(staged)
        defer { try? file.close() }
        try file.write(contentsOf: header(frames: profile.frames))
        let replace = changed.union(swapped).union(soundFont.ids)
        if layers.isEmpty {
            try SPCAnalysis.stream(source, frames: 0..<profile.frames, shifts: shifts, muteMask: muteMask, replace: replace) { first, pcm in
                if first + pcm.count/2 <= profile.musicFrames || profile.fadeFrames == 0 {
                    try file.write(contentsOf: Data(buffer: pcm))
                } else {
                    let block = (0..<pcm.count).map { i in
                        Int16((Double(pcm[i])*profile.gain(first+i/2)).rounded())
                    }
                    try block.withUnsafeBufferPointer { try file.write(contentsOf: Data(buffer: $0)) }
                }
            }
        } else {
            let mixURL = scratch.appendingPathComponent("mixed-int32")
            var peak = Int32(0)
            do {
                let mixed = try writer(mixURL)
                defer { try? mixed.close() }
                try SPCAnalysis.stream(source, frames: 0..<profile.frames, shifts: shifts, muteMask: muteMask, replace: replace) { first, pcm in
                    var block = pcm.map(Int32.init)
                    for layer in layers { try layer.add(to: &block, start: first) }
                    for i in block.indices {
                        block[i] = Int32((Double(block[i])*profile.gain(first+i/2)).rounded())
                        peak = max(peak, abs(block[i]))
                    }
                    try block.withUnsafeBufferPointer { try mixed.write(contentsOf: Data(buffer: $0)) }
                }
            }
            let gain = min(1,Double(Int16.max)/Double(max(1,peak)))
            let mixed = try FileHandle(forReadingFrom: mixURL)
            defer { try? mixed.close() }
            for first in stride(from: 0, to: profile.frames, by: 4096) {
                try Task.checkCancellation()
                let count = min(4096,profile.frames-first)*2
                let bytes = try exact(mixed, count: count*4)
                let block: [Int16] = bytes.withUnsafeBytes { raw in
                    (0..<count).map { i in
                        let value = Int32(littleEndian:raw.loadUnaligned(fromByteOffset: i*4, as: Int32.self))
                        return Int16(clamping: Int((Double(value)*gain).rounded()))
                    }
                }
                try block.withUnsafeBufferPointer { try file.write(contentsOf: Data(buffer: $0)) }
            }
        }
        try file.close()
        try FileManager.default.moveItem(at: staged, to: out)
        return RenderResult(url: out, voices: profile.voices, seconds: profile.seconds)
    }
}
