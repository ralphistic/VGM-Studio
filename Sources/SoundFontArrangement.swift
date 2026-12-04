import Foundation

struct EmbeddedSoundFontBank: Codable, Equatable, Sendable {
    let id: UUID
    let bytes: Data
}

struct SoundFontAssignment: Codable, Equatable, Sendable {
    var ids: Set<Int>
    let preset: SavedSoundFontPreset
    var root: Int? = nil
}

/// Assets live inside the project, once per bank, even with multiple assigned presets.
struct SoundFontArrangement: Codable, Equatable, Sendable {
    var banks: [EmbeddedSoundFontBank] = []
    var groups: [SoundFontAssignment] = []
    static let maxNotes = 48
    static let maxFrames = 44_100 * 22

    var ids: Set<Int> { groups.reduce(into: Set<Int>()) { $0.formUnion($1.ids) } }

    func validated(available: Set<Int>, excluding: Set<Int>) -> Bool {
        guard groups.count <= 16, banks.count <= 4 else { return false }
        var totalBytes = 0, presets: [UUID:Set<UInt32>] = [:]
        for bank in banks {
            guard bank.bytes.count <= SoundFontBank.maxBytes, presets[bank.id] == nil else { return false }
            totalBytes += bank.bytes.count
            guard totalBytes <= SoundFontBank.maxBytes,
                  let directory = try? SoundFontBank.presets(in: bank.bytes) else { return false }
            presets[bank.id] = Set(directory.map(\.id))
        }
        var used = Set<Int>()
        for group in groups {
            guard group.preset.valid, group.root.map({ (0...127).contains($0) }) != false, !group.ids.isEmpty, group.ids.isSubset(of: available),
                  group.ids.isDisjoint(with: excluding), group.ids.isDisjoint(with: used),
                  presets[group.preset.bankID]?.contains(group.preset.preset.id) == true else { return false }
            used.formUnion(group.ids)
            guard used.count <= Self.maxNotes else { return false }
        }
        return Set(presets.keys) == Set(groups.map { $0.preset.bankID })
    }

    func keeping(_ available: Set<Int>) -> Self {
        let kept = groups.compactMap { group -> SoundFontAssignment? in
            let ids = group.ids.intersection(available)
            return ids.isEmpty ? nil : .init(ids: ids, preset: group.preset, root: group.root)
        }
        let usedBanks = Set(kept.map { $0.preset.bankID })
        return .init(banks: banks.filter { usedBanks.contains($0.id) }, groups: kept)
    }

    func applying(_ preset: SavedSoundFontPreset, ids chosen: Set<Int>, bank: EmbeddedSoundFontBank, root: Int? = nil) -> Self {
        guard !chosen.isEmpty, preset.bankID == bank.id else { return self }
        let priorBank = banks.first { $0.id == bank.id } ?? bank
        var next = keeping(ids.subtracting(chosen))
        if let index = next.groups.firstIndex(where: { $0.preset == preset && $0.root == root }) {
            next.groups[index].ids.formUnion(chosen)
        } else { next.groups.append(.init(ids: chosen, preset: preset, root: root)) }
        if !next.banks.contains(where: { $0.id == bank.id }) { next.banks.append(priorBank) }
        return next
    }
}

enum GenesisInstrumentMix {
    static func render(source: Data, score: FMScore, notes: [FMNote], muteMask: Int32,
                       brr: [StudioBRRAssignment], soundFont: SoundFontArrangement, to out: URL) throws {
        let available = Set(notes.filter { (0..<6).contains($0.channel) }.map(\.id))
        guard let brrIDs = StudioBRRAssignment.checkedIDs(brr, available: available),
              soundFont.validated(available: available, excluding: brrIDs) else {
            throw PlaybackError(message: "Invalid or conflicting instrument assignments")
        }
        let replaced = brrIDs.union(soundFont.ids)
        let base = try score.arrangement(source: source, edited: notes.filter { !replaced.contains($0.id) })
        let oldClips = try BRRMixClip.replacements(brr, notes: notes, muteMask: muteMask)
        let sfClips = try renderSoundFont(soundFont, notes: notes, muteMask: muteMask,
                                         scratch: out.deletingLastPathComponent())
        let all = oldClips + sfClips
        let length = max(StudioTimeline.editedLength(original: score.duration, notes: notes),
                         all.map { $0.start + $0.frames }.max() ?? 0)
        _ = try renderWAV(base, to: out, muteMask: muteMask, frameLimit: length, exactLength: true, brrClips: all)
    }

    private struct Event {
        let bankID: UUID
        let preset: SoundFontPreset
        let note: UInt8
        let start: Int
        let gate: Int
        let tail: Int
    }

    private static func renderSoundFont(_ arrangement: SoundFontArrangement, notes: [FMNote],
                                        muteMask: Int32, scratch: URL) throws -> [BRRMixClip] {
        guard !arrangement.groups.isEmpty else { return [] }
        let assignments = Dictionary(uniqueKeysWithValues: arrangement.groups.flatMap { group in
            group.ids.map { ($0, group.preset) }
        })
        var events: [Event] = [], budget = 0
        for channel in 0..<6 where muteMask & (1 << channel) == 0 {
            let sorted = notes.filter { $0.channel == channel }.sorted {
                let a = $0.start + $0.offset, b = $1.start + $1.offset
                return a == b ? $0.id < $1.id : a < b
            }
            for (index,note) in sorted.enumerated() {
                guard let preset = assignments[note.id] else { continue }
                let start = max(0,note.start + note.offset)
                let next = index+1 < sorted.count ? sorted[index+1].start + sorted[index+1].offset : StudioTimeline.maxFrames
                let stop = min(next, StudioTimeline.maxFrames, note.end + note.offset + note.resize)
                let gate = stop - start
                guard gate > 0 else { continue }
                let tail = min(11_025, max(0,next - stop), max(0,StudioTimeline.maxFrames - stop))
                budget += gate + tail
                guard gate <= 44_100 * 20, budget <= SoundFontArrangement.maxFrames else {
                    throw PlaybackError(message: "Use a shorter SoundFont selection (up to 22 seconds of stored audio)")
                }
                let pitch = UInt8(max(0,min(127,Int((note.pitch + Double(note.shift)).rounded()))))
                events.append(.init(bankID: preset.bankID, preset: preset.preset, note: pitch,
                                    start: start, gate: gate, tail: tail))
            }
        }
        let folder = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var urls: [UUID:URL] = [:]
        for bank in arrangement.banks {
            let url = folder.appendingPathComponent(bank.id.uuidString + ".sf2")
            try bank.bytes.write(to: url, options: .atomic)
            urls[bank.id] = url
        }
        return try events.map { event in
            try Task.checkCancellation()
            guard let url = urls[event.bankID] else { throw PlaybackError(message: "Project is missing its SoundFont bank") }
            let pcm = try SoundFontSampler.render(bankURL: url, preset: event.preset, note: event.note,
                                                  gate: event.gate, tail: event.tail)
            return BRRMixClip(start: event.start, frames: event.gate + event.tail, pcm: pcm, sampleRate: 44_100)
        }
    }
}
