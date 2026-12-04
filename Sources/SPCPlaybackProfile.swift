import Foundation

struct SPCPlaybackProfile: Equatable, Sendable {
    static let rate = 32000
    static let maxSeconds = 300
    let musicFrames: Int
    let fadeFrames: Int
    let voices: [String]
    let isCapped: Bool
    var frames: Int { musicFrames + fadeFrames }
    var seconds: Double { Double(frames) / Double(Self.rate) }
    var fadeStartSeconds: Double? { fadeFrames > 0 ? Double(musicFrames) / Double(Self.rate) : nil }

    func gain(_ frame: Int) -> Double {
        guard fadeFrames > 0, frame >= musicFrames else { return 1 }
        return max(0, Double(frames - frame - 1) / Double(max(1, fadeFrames - 1)))
    }

    static func read(_ data: Data) throws -> Self {
        guard data.count >= 0x10180, data.starts(with: SPCAnalysis.signature) else {
            throw PlaybackError(message: "Invalid SNES file")
        }
        var handle: OpaquePointer?
        let load = data.withUnsafeBytes { gme_open_data($0.baseAddress, $0.count, &handle, 44100) }
        if let load { throw PlaybackError(message: String(cString: load)) }
        guard let handle else { throw PlaybackError(message: "Could not read SNES track length") }
        defer { gme_delete(handle) }
        var info: UnsafeMutablePointer<gme_info_t>?
        let status = gme_track_info(handle, &info, 0)
        if let status { throw PlaybackError(message: String(cString: status)) }
        guard let info else { throw PlaybackError(message: "No SNES track information") }
        defer { gme_free_info(info) }
        let tagged = Int(info.pointee.length)
        let ms = tagged > 0 ? tagged : max(1000, Int(info.pointee.play_length))
        let fade = max(0, Int(info.pointee.fade_length))
        let music = min(maxSeconds*1000, ms) * (rate/1000)
        let tail = min(fade * (rate/1000), max(0,maxSeconds*rate-music))
        let names = (0..<gme_voice_count(handle)).map { index in
            gme_voice_name(handle,index).map { String(cString:$0) } ?? "Voice \(index+1)"
        }
        return Self(musicFrames: music, fadeFrames: tail, voices: names.isEmpty ? (1...8).map { "Voice \($0)" } : names,
                    isCapped: ms + fade > maxSeconds*1000)
    }
}
