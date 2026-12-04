import Foundation

struct StudioLayout: Codable, Equatable {
    static let lanes = [0,1,2,3,4,5,6,8,9,10,11]
    var order = StudioLayout.lanes
    var height = 1.0
    var laneHeights: [Int:Double] = [:]
    var valid: Bool {
        order.sorted() == Self.lanes && (0.5...3).contains(height)
            && laneHeights.allSatisfy { Self.lanes.contains($0.key) && (0.5...3).contains($0.value) }
    }
}

struct StudioBRRAssignment: Codable, Equatable {
    let ids: Set<Int>
    let instrument: BRRInstrument
}

struct StudioFMAssignment: Codable, Equatable {
    let id: Int
    let instrument: FMInstrument
    var root: Int
    var valid: Bool { (0..<100_000).contains(id) && (0...127).contains(root) && instrument.valid }
}

struct StudioFMGroup: Codable, Equatable {
    static let maxNotes = 4096
    static let maxGroups = 128
    let ids: Set<Int>
    let instrument: FMInstrument
    let root: Int
    var valid: Bool {
        !ids.isEmpty && ids.count <= Self.maxNotes && ids.allSatisfy { (0..<100_000).contains($0) }
            && (0...127).contains(root) && instrument.valid
    }

    static func removing(_ ids: Set<Int>, from groups: [Self]) -> [Self] {
        groups.compactMap { group in
            let kept = group.ids.subtracting(ids)
            return kept.isEmpty ? nil : Self(ids: kept, instrument: group.instrument, root: group.root)
        }
    }

    static func applying(_ change: Self, to groups: [Self]) -> [Self] {
        var result = removing(change.ids, from: groups)
        if let index = result.firstIndex(where: { $0.instrument == change.instrument && $0.root == change.root }) {
            result[index] = Self(ids: result[index].ids.union(change.ids), instrument: change.instrument, root: change.root)
        } else { result.append(change) }
        return result
    }

    static func checkedIDs(_ groups: [Self]) -> Set<Int>? {
        guard groups.count <= maxGroups else { return nil }
        var found = Set<Int>()
        for group in groups {
            guard group.valid, found.isDisjoint(with: group.ids) else { return nil }
            found.formUnion(group.ids)
            if found.count > maxNotes { return nil }
        }
        return found
    }
}

extension StudioBRRAssignment {
    static let maxGroups = 32
    static let maxNotes = 512
    static func removing(_ ids: Set<Int>, from groups: [Self]) -> [Self] {
        groups.compactMap { group in
            let kept = group.ids.subtracting(ids)
            return kept.isEmpty ? nil : Self(ids: kept, instrument: group.instrument)
        }
    }
    static func applying(_ change: Self, to groups: [Self]) -> [Self] {
        var result = removing(change.ids, from: groups)
        if let index = result.firstIndex(where: { $0.instrument == change.instrument }) {
            result[index] = Self(ids: result[index].ids.union(change.ids), instrument: change.instrument)
        } else { result.append(change) }
        return result
    }
    static func checkedIDs(_ groups: [Self], available: Set<Int>) -> Set<Int>? {
        guard groups.count <= maxGroups else { return nil }
        var found = Set<Int>()
        for group in groups {
            guard group.instrument.valid, !group.ids.isEmpty, group.ids.isSubset(of: available),
                  found.isDisjoint(with: group.ids) else { return nil }
            found.formUnion(group.ids)
            if found.count > maxNotes { return nil }
        }
        return found
    }
}

/// Portable, self-contained session. The original command stream stays byte-for-byte intact.
struct StudioProject: Codable, Equatable {
    static let sourceLimit = 64 * 1024 * 1024
    static let fileLimit = 128 * 1024 * 1024
    let version: Int
    let title: String
    let source: Data
    let notes: [FMNote]
    var layout: StudioLayout?
    var muted: [Int]?
    var soloed: [Int]?
    var spcPitch: [Int:Int]?
    var spcTiming: [Int:SPCTimingEdit]?
    var brrAssignment: StudioBRRAssignment?
    var fmAssignment: StudioFMAssignment?
    var fmGroups: [StudioFMGroup]?
    var brrGroups: [StudioBRRAssignment]?
    var soundFont: SoundFontArrangement?

    var resolvedFM: [StudioFMGroup] {
        fmGroups ?? fmAssignment.map { [StudioFMGroup(ids: [$0.id], instrument: $0.instrument, root: $0.root)] } ?? []
    }
    var resolvedBRR: [StudioBRRAssignment] {
        brrGroups ?? brrAssignment.map { [$0] } ?? []
    }

    init(title: String, source: Data, notes: [FMNote], layout: StudioLayout? = nil, muted: [Int]? = nil, soloed: [Int]? = nil, spcPitch: [Int:Int]? = nil,
         brrAssignment: StudioBRRAssignment? = nil, fmAssignment: StudioFMAssignment? = nil, spcTiming: [Int:SPCTimingEdit]? = nil,
         fmGroups: [StudioFMGroup]? = nil, brrGroups: [StudioBRRAssignment]? = nil, soundFont: SoundFontArrangement? = nil) {
        self.version = soundFont?.groups.isEmpty == false ? 2 : 1; self.title = title; self.source = source; self.notes = notes
        self.layout = layout; self.muted = muted; self.soloed = soloed; self.spcPitch = spcPitch
        self.brrAssignment = brrAssignment; self.fmAssignment = fmAssignment; self.spcTiming = spcTiming
        self.fmGroups = fmGroups; self.brrGroups = brrGroups; self.soundFont = soundFont
    }

    func encode() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.fileLimit else { throw PlaybackError(message: "Project exceeds 128 MB") }
        return data
    }

    static func open(_ data: Data) throws -> (StudioProject, FMScore) {
        let (project, score) = try openAny(data)
        guard let score else { throw PlaybackError(message: "Not a Genesis project") }
        return (project, score)
    }

    static func openAny(_ data: Data) throws -> (StudioProject, FMScore?) {
        guard data.count <= fileLimit else { throw PlaybackError(message: "Project exceeds 128 MB") }
        let p = try JSONDecoder().decode(Self.self, from: data)
        guard p.version == (p.soundFont?.groups.isEmpty == false ? 2 : 1) else { throw PlaybackError(message: "This project was saved by an unsupported version of VGM Studio") }
        guard !p.source.isEmpty, p.source.count <= sourceLimit else { throw PlaybackError(message: "Invalid project source") }
        guard p.layout?.valid != false, (p.muted ?? []).allSatisfy({ (0..<31).contains($0) }),
              (p.soloed?.count ?? 0) <= 1, (p.soloed ?? []).allSatisfy({ (0..<31).contains($0) })
        else { throw PlaybackError(message: "Project contains invalid lane or mix settings") }
        if let shifts = p.spcPitch {
            guard p.source.count >= 0x10180, p.source.starts(with: SPCAnalysis.signature), p.notes.isEmpty,
                  p.brrAssignment == nil, p.brrGroups == nil, p.fmAssignment?.valid != false,
                  let fmIDs = StudioFMGroup.checkedIDs(p.resolvedFM),
                  fmIDs.isDisjoint(with: Set((p.spcTiming ?? [:]).keys)),
                  p.soundFont?.groups.allSatisfy({ $0.root != nil }) != false,
                  p.soundFont?.validated(available: Set(p.soundFont?.ids.filter { (0..<100_000).contains($0) } ?? []),
                                         excluding: fmIDs.union((p.spcTiming ?? [:]).keys)) != false,
                  (p.spcTiming?.count ?? 0) <= SPCTimingEdit.maxEdits,
                  (p.spcTiming ?? [:]).allSatisfy({ (0..<100_000).contains($0.key) && $0.value.valid }),
                  shifts.count <= 100_000,
                  shifts.allSatisfy({ (0..<100_000).contains($0.key) && (-24...24).contains($0.value) })
            else { throw PlaybackError(message: "Invalid SNES project or pitch edits") }
            return (p, nil)
        }
        let score = try FMScore.parse(p.source)
        let originals = Dictionary(uniqueKeysWithValues: score.notes.map { ($0.id, $0) })
        var seen = Set<Int>()
        let maxFrames = StudioTimeline.maxFrames
        for n in p.notes {
            guard seen.insert(n.id).inserted, let original = originals[n.id],
                  n.channel == original.channel, n.start == original.start,
                  n.end == original.end, n.pitch == original.pitch,
                  (-127...127).contains(n.shift),
                  (-maxFrames...maxFrames).contains(n.offset),
                  (-maxFrames...maxFrames).contains(n.resize),
                  n.start + n.offset >= 0,
                  n.end - n.start + n.resize > 0,
                  (0..<6).contains(n.channel)
                    ? n.patch.count == 30 && n.patch.allSatisfy({ (0...255).contains($0) })
                    : n.patch == original.patch
            else { throw PlaybackError(message: "Project contains invalid note edits") }
        }
        let available = Set(p.notes.filter { (0..<6).contains($0.channel) }.map(\.id))
        guard p.fmAssignment == nil, p.fmGroups == nil, p.spcTiming == nil,
              let brrIDs = StudioBRRAssignment.checkedIDs(p.resolvedBRR, available: available),
              p.soundFont?.validated(available: available, excluding: brrIDs) != false,
              p.soundFont?.groups.allSatisfy({ $0.root == nil }) != false
        else { throw PlaybackError(message: "Invalid cross-console assignment") }
        return (p, score)
    }
}
