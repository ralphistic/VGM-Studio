import Foundation

private func check(_ error: UnsafePointer<CChar>?) throws {
    if let error { throw PlaybackError(message: String(cString: error)) }
}
struct RenderResult: Sendable {
    let url: URL
    let voices: [String]
    let seconds: Double
}
func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}
func renderWAV(_ data: Data, to out: URL, muteMask: Int32 = 0, frameLimit: Int = 44100 * 60, exactLength: Bool = false, brrClips: [BRRMixClip] = []) throws -> RenderResult {
    guard !data.isEmpty, data.count <= StudioProject.sourceLimit else { throw PlaybackError(message: "Empty or oversized music file") }
    let rate: Int32 = 44100
    var emu: OpaquePointer?
    try data.withUnsafeBytes { bytes in
        try check(gme_open_data(bytes.baseAddress, bytes.count, &emu, rate))
    }
    guard let emu else { throw PlaybackError(message: "Unable to open music file") }
    defer { gme_delete(emu) }
    gme_ignore_silence(emu, 1) // Preserve source timeline for note editing.
    try check(gme_start_track(emu, 0))
    let voices = (0..<gme_voice_count(emu)).map { index in
        gme_voice_name(emu, index).map { String(cString: $0) } ?? "Channel \(index + 1)"
    }
    gme_mute_voices(emu, muteMask)
    let maxFrames = min(StudioTimeline.maxFrames, max(1, frameLimit))
    let complete = out.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
    defer { try? FileManager.default.removeItem(at: complete) }
    try Data(repeating: 0, count: 44).write(to: complete)
    let file = try FileHandle(forWritingTo: complete)
    defer { try? file.close() }
    try file.seek(toOffset: 44)
    var samples = [Int16](repeating: 0, count: 8192)
    var frames = 0
    while frames < maxFrames && (exactLength || gme_track_ended(emu) == 0) {
        try Task.checkCancellation()
        let count = min(4096, maxFrames - frames)
        try samples.withUnsafeMutableBufferPointer { buf in
            try check(gme_play(emu, Int32(count * 2), buf.baseAddress))
        }
        if !brrClips.isEmpty { BRRMixClip.mix(brrClips, at: frames, count: count, into: &samples) }
        let pcm = samples.withUnsafeBytes { Data($0.prefix(count * 4)) }
        try file.write(contentsOf: pcm)
        frames += count
    }
    guard frames > 0 else { throw PlaybackError(message: "No audio decoded") }
    let pcmBytes = frames * 4
    var wav = Data("RIFF".utf8)
    appendLE(UInt32(36 + pcmBytes), to: &wav)
    wav.append(contentsOf: "WAVEfmt ".utf8)
    appendLE(UInt32(16), to: &wav)
    appendLE(UInt16(1), to: &wav)
    appendLE(UInt16(2), to: &wav)
    appendLE(UInt32(rate), to: &wav)
    appendLE(UInt32(rate * 4), to: &wav)
    appendLE(UInt16(4), to: &wav)
    appendLE(UInt16(16), to: &wav)
    wav.append(contentsOf: "data".utf8)
    appendLE(UInt32(pcmBytes), to: &wav)
    try file.seek(toOffset: 0)
    try file.write(contentsOf: wav)
    try file.close()
    try FileManager.default.moveItem(at: complete, to: out)
    return RenderResult(url: out, voices: voices, seconds: Double(frames) / Double(rate))
}

func writeSNESWAV(_ samples: [Int16], to out: URL) throws {
    let byteCount = samples.count * MemoryLayout<Int16>.size
    guard samples.count.isMultiple(of: 2), byteCount > 0, byteCount <= 7_680_000
    else { throw PlaybackError(message: "Invalid SNES WAV data") }
    var wav = Data("RIFF".utf8)
    appendLE(UInt32(36 + byteCount), to: &wav)
    wav.append(contentsOf: "WAVEfmt ".utf8)
    appendLE(UInt32(16), to: &wav)
    appendLE(UInt16(1), to: &wav)
    appendLE(UInt16(2), to: &wav)
    appendLE(UInt32(32_000), to: &wav)
    appendLE(UInt32(128_000), to: &wav)
    appendLE(UInt16(4), to: &wav)
    appendLE(UInt16(16), to: &wav)
    wav.append(contentsOf: "data".utf8)
    appendLE(UInt32(byteCount), to: &wav)
    samples.withUnsafeBytes { wav.append(contentsOf: $0) }
    try wav.write(to: out, options: .atomic)
}

func renderGMEBlocks(_ data: Data, rate: Int32, frames: Int,
                     consume: (Int, UnsafeBufferPointer<Int16>) throws -> Void) throws {
    guard frames > 0, frames <= StudioTimeline.maxFrames else { throw PlaybackError(message: "Replacement exceeds the render limit") }
    var emu: OpaquePointer?
    try data.withUnsafeBytes { bytes in try check(gme_open_data(bytes.baseAddress, bytes.count, &emu, rate)) }
    guard let emu else { throw PlaybackError(message: "Unable to open FM replacement") }
    defer { gme_delete(emu) }
    gme_ignore_silence(emu, 1)
    try check(gme_start_track(emu, 0))
    var pcm = [Int16](repeating: 0, count: 8192)
    for first in stride(from: 0, to: frames, by: 4096) {
        try Task.checkCancellation()
        let count = min(4096, frames - first)
        try pcm.withUnsafeMutableBufferPointer { buf in
            try check(gme_play(emu, Int32(count * 2), buf.baseAddress))
            try consume(first, UnsafeBufferPointer(start: buf.baseAddress, count: count*2))
        }
    }
}

func renderGMEPCM(_ data: Data, rate: Int32, frames: Int) throws -> [Int16] {
    guard frames <= 1_920_000 else { throw PlaybackError(message: "Replacement exceeds the in-memory preview limit") }
    var pcm: [Int16] = []
    try renderGMEBlocks(data, rate: rate, frames: frames) { _, samples in pcm.append(contentsOf: samples) }
    return pcm
}
