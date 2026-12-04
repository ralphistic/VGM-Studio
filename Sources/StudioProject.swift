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

    init(title: String, source: Data, notes: [FMNote], layout: StudioLayout? = nil, muted: [Int]? = nil, soloed: [Int]? = nil, spcPitch: [Int:Int]? = nil,
         brrAssignment: StudioBRRAssignment? = nil, fmAssignment: StudioFMAssignment? = nil, spcTiming: [Int:SPCTimingEdit]? = nil) {
        self.version = 1; self.title = title; self.source = source; self.notes = notes
        self.layout = layout; self.muted = muted; self.soloed = soloed; self.spcPitch = spcPitch
        self.brrAssignment = brrAssignment; self.fmAssignment = fmAssignment; self.spcTiming = spcTiming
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
        guard p.version == 1 else { throw PlaybackError(message: "This project was saved by an unsupported version of VGM Studio") }
        guard !p.source.isEmpty, p.source.count <= sourceLimit else { throw PlaybackError(message: "Invalid project source") }
        guard p.layout?.valid != false, (p.muted ?? []).allSatisfy({ (0..<31).contains($0) }),
              (p.soloed?.count ?? 0) <= 1, (p.soloed ?? []).allSatisfy({ (0..<31).contains($0) })
        else { throw PlaybackError(message: "Project contains invalid lane or mix settings") }
        if let shifts = p.spcPitch {
            guard p.source.count >= 0x10180, p.source.starts(with: SPCAnalysis.signature), p.notes.isEmpty,
                  p.brrAssignment == nil, p.fmAssignment?.valid != false,
                  (p.spcTiming?.count ?? 0) <= SPCTimingEdit.maxEdits,
                  (p.spcTiming ?? [:]).allSatisfy({ (0..<100_000).contains($0.key) && $0.value.valid }),
                  p.fmAssignment.map({ p.spcTiming?[$0.id] == nil }) != false,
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
        guard p.fmAssignment == nil, p.spcTiming == nil,
              p.brrAssignment.map({ assignment in
                  assignment.instrument.valid && assignment.ids.count <= 512
                      && assignment.ids.isSubset(of: Set(p.notes.filter { (0..<6).contains($0.channel) }.map(\.id)))
              }) != false
        else { throw PlaybackError(message: "Invalid cross-console assignment") }
        return (p, score)
    }
}
