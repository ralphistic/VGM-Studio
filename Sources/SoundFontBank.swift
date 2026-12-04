import Foundation

struct SoundFontPreset: Codable, Equatable, Identifiable, Sendable {
    let bank: UInt16
    let program: UInt8
    let name: String

    var id: UInt32 { UInt32(bank) * 128 + UInt32(program) }
    var valid: Bool { bank <= 128 && program < 128 && !name.isEmpty }
}

/// A saved preset identifies a bank file and address, not a mutable URL or a list index.
struct SavedSoundFontPreset: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let bankID: UUID
    let preset: SoundFontPreset
    var name: String

    var valid: Bool {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return preset.valid && !label.isEmpty && label.count <= 100
    }
}

enum SoundFontBank {
    static let maxBytes = 48 * 1024 * 1024
    private struct Chunk {
        var key: String
        var payload: Range<Int>
    }

    /// Read names and exact addresses without decoding or copying the sample pool.
    static func presets(in data: Data) throws -> [SoundFontPreset] {
        guard data.count >= 12, data.count <= maxBytes else {
            throw PlaybackError(message: "Use an SF2 bank no larger than 48 MB")
        }
        return try data.withUnsafeBytes { bytes in
            func text(_ range: Range<Int>) -> String {
                let field = bytes[range].prefix(while: { $0 != 0 })
                return (String(bytes: field, encoding: .utf8) ?? String(bytes: field, encoding: .isoLatin1) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func u16(_ p: Int) -> UInt16 { UInt16(bytes[p]) | (UInt16(bytes[p+1]) << 8) }
            func u32(_ p: Int) -> Int { Int(u16(p)) | (Int(u16(p+2)) << 16) }
            func malformed() -> PlaybackError { PlaybackError(message: "The SoundFont bank is incomplete or damaged") }
            func chunks(in range: Range<Int>) throws -> [Chunk] {
                var chunks: [Chunk] = [], at = range.lowerBound
                while at < range.upperBound {
                    guard range.upperBound - at >= 8, chunks.count < 4_096 else { throw malformed() }
                    let size = u32(at+4), start = at+8, padded = size + size % 2
                    guard padded <= range.upperBound - start else { throw malformed() }
                    chunks.append(Chunk(key: text(at..<at+4), payload: start..<start+size))
                    at = start+padded
                }
                return chunks
            }
            func get(_ id: String, from chunks: [Chunk]) throws -> Range<Int> {
                let found = chunks.filter { $0.key == id }
                guard found.count == 1, let chunk = found.first else { throw malformed() }
                return chunk.payload
            }
            guard text(0..<4) == "RIFF", text(8..<12) == "sfbk" else {
                throw PlaybackError(message: "Choose a SoundFont 2 (.sf2) bank")
            }
            let fileEnd = u32(4) + 8
            guard fileEnd >= 12, fileEnd <= bytes.count, bytes.count - fileEnd <= 1 else { throw malformed() }
            var lists: [String: Range<Int>] = [:]
            for list in try chunks(in: 12..<fileEnd) where list.key == "LIST" {
                let start = list.payload.lowerBound
                guard list.payload.count >= 4 else { throw malformed() }
                let id = text(start..<start+4)
                guard ["INFO","sdta","pdta"].contains(id) else { continue }
                guard lists.updateValue(start+4..<list.payload.upperBound, forKey: id) == nil else { throw malformed() }
            }
            guard let info = lists["INFO"], let samples = lists["sdta"], let definitions = lists["pdta"] else {
                throw malformed()
            }
            let version = try get("ifil", from: chunks(in: info))
            guard version.count >= 4, u16(version.lowerBound) == 2 else {
                throw PlaybackError(message: "This bank is not an uncompressed SoundFont 2 file")
            }
            let smpl = try get("smpl", from: chunks(in: samples))
            guard smpl.count > 0, smpl.count.isMultiple(of: 2) else { throw malformed() }
            let defs = try chunks(in: definitions)
            let phdr = try get("phdr", from: defs), pbag = try get("pbag", from: defs)
            guard phdr.count >= 76, phdr.count.isMultiple(of: 38), phdr.count / 38 <= 4_097,
                  pbag.count >= 4, pbag.count.isMultiple(of: 4) else { throw malformed() }
            // Terminal phdr stores the terminal pbag index; neither is an instrument.
            let terminal = phdr.upperBound - 38
            guard Int(u16(terminal+24)) == pbag.count / 4 - 1 else { throw malformed() }
            var result: [SoundFontPreset] = [], seen = Set<UInt32>(), previousBag = 0
            for at in stride(from: phdr.lowerBound, to: terminal, by: 38) {
                let program = u16(at+20), bank = u16(at+22), bag = Int(u16(at+24))
                let nextBag = Int(u16(at+38+24))
                guard bag >= previousBag, bag <= nextBag, nextBag < pbag.count / 4 else { throw malformed() }
                previousBag = bag
                guard program <= 127, bank <= 128, nextBag > bag else { continue }
                let name = text(at..<at+20)
                let preset = SoundFontPreset(bank: bank, program: UInt8(program),
                                            name: name.isEmpty ? "Bank \(bank), program \(program)" : name)
                if seen.insert(preset.id).inserted { result.append(preset) }
            }
            guard !result.isEmpty else { throw PlaybackError(message: "This SoundFont has no playable presets") }
            return result
        }
    }
}
