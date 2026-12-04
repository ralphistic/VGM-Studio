import Foundation

/// Portable, self-contained session. The original command stream stays byte-for-byte intact.
struct StudioProject: Codable, Equatable {
    static let sourceLimit = 64 * 1024 * 1024
    static let fileLimit = 128 * 1024 * 1024
    let version: Int
    let title: String
    let source: Data
    let notes: [FMNote]

    init(title: String, source: Data, notes: [FMNote]) {
        self.version = 1; self.title = title; self.source = source; self.notes = notes
    }

    func encode() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.fileLimit else { throw PlaybackError(message: "Project exceeds 128 MB") }
        return data
    }

    static func open(_ data: Data) throws -> (StudioProject, FMScore) {
        guard data.count <= fileLimit else { throw PlaybackError(message: "Project exceeds 128 MB") }
        let p = try JSONDecoder().decode(Self.self, from: data)
        guard p.version == 1 else { throw PlaybackError(message: "This project was saved by an unsupported version of VGM Studio") }
        guard !p.source.isEmpty, p.source.count <= sourceLimit else { throw PlaybackError(message: "Invalid project source") }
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
        return (p, score)
    }
}
