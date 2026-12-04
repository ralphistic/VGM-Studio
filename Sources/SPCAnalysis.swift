import Foundation

struct SPCPitchPoint: Sendable, Equatable {
    let clock: Int64
    let rate: Int
}

struct SPCVoiceNote: Identifiable, Sendable, Equatable {
    let id: Int
    let voice: Int
    let source: Int
    let start: Int64
    let end: Int64
    let pitch: [SPCPitchPoint]
}

struct SPCSample: Identifiable, Sendable, Equatable {
    let id: Int
    let brr: Data
    let loopByteOffset: Int?
}

struct SPCAnalysis: Sendable {
    static let clockRate = 1_024_000.0
    static let maxFrames = 32_000 * 300
    static let signature = Data("SNES-SPC700 Sound File Data".utf8)
    let notes: [SPCVoiceNote]
    let samples: [SPCSample]
    let seconds: Double
    let truncated: Bool

    static func analyze(_ data: Data, seconds: Double) throws -> SPCAnalysis {
        guard data.count >= 0x10180, data.starts(with: signature), seconds.isFinite, seconds > 0
        else { throw PlaybackError(message: "Unsupported SPC snapshot") }
        let frames = Int32(max(1, min(Double(maxFrames), (seconds * 32000).rounded(.up))))
        let decoder = SPCTraceDecoder(dsp: Array(data[0x10100..<0x10180]), end: Int64(frames) * 32)
        let status = data.withUnsafeBytes { bytes in
            studio_spc_trace(bytes.baseAddress, Int32(clamping: bytes.count), frames, { context, clock, address, value in
                guard let context else { return }
                Unmanaged<SPCTraceDecoder>.fromOpaque(context).takeUnretainedValue().write(clock, Int(address), Int(value))
            }, Unmanaged.passUnretained(decoder).toOpaque())
        }
        if let status { throw PlaybackError(message: String(cString: status)) }
        let notes = decoder.finish()
        let ram = Array(data[0x100..<0x10100])
        let directory = Int(data[0x1015d]) << 8
        let samples = Set(notes.map { $0.source }).sorted().compactMap { source in
            readSample(source, ram: ram, directory: directory)
        }
        return SPCAnalysis(notes: notes, samples: samples, seconds: Double(frames)/32000, truncated: decoder.truncated)
    }

    static func render(_ data: Data, seconds: Double, shifts: [Int:Int], muteMask: UInt8 = 0, replace: Set<Int> = [],
                       hold: SPCVoiceNote? = nil, silenceHold: Bool = false) throws -> [Int16] {
        guard data.count >= 0x10180, data.starts(with: signature), seconds.isFinite, seconds > 0,
              Set(shifts.keys).union(replace).count <= 100_000,
              replace.allSatisfy({ (0..<100_000).contains($0) }),
              shifts.allSatisfy({ (0..<100_000).contains($0.key) && (-24...24).contains($0.value) })
        else { throw PlaybackError(message: "Invalid SNES preview or pitch edits") }
        let frames = Int32(max(1, min(1_920_000, (seconds * 32000).rounded(.up))))
        let edits = Set(shifts.keys).union(replace).sorted().map { id in
            studio_spc_pitch_edit(note_id: Int32(id), semitones: Int32(shifts[id] ?? 0), mute_original: replace.contains(id) ? 1 : 0)
        }
        var samples = [Int16](repeating: 0, count: Int(frames) * 2)
        let status = data.withUnsafeBytes { input in
            edits.withUnsafeBufferPointer { changes in
                samples.withUnsafeMutableBufferPointer { output in
                    if let hold {
                        return studio_spc_render_hold(input.baseAddress, Int32(clamping: input.count), frames, changes.baseAddress,
                                                      Int32(clamping: changes.count), muteMask, Int32(clamping: hold.id),
                                                      hold.end, silenceHold ? 1 : 0, output.baseAddress)
                    }
                    return studio_spc_render(input.baseAddress, Int32(clamping: input.count), frames, changes.baseAddress,
                                             Int32(clamping: changes.count), muteMask, output.baseAddress)
                }
            }
        }
        if let status { throw PlaybackError(message: String(cString: status)) }
        return samples
    }

    static func stream(_ data: Data, frames: Range<Int>, shifts: [Int:Int] = [:], muteMask: UInt8 = 0,
                       replace: Set<Int> = [], hold: SPCVoiceNote? = nil, silenceHold: Bool = false,
                       consume: @escaping (Int, UnsafeBufferPointer<Int16>) throws -> Void) throws {
        guard data.count >= 0x10180, data.starts(with: signature), !frames.isEmpty,
              frames.lowerBound >= 0, frames.upperBound <= maxFrames,
              Set(shifts.keys).union(replace).count <= 100_000,
              replace.allSatisfy({ (0..<100_000).contains($0) }),
              shifts.allSatisfy({ (0..<100_000).contains($0.key) && (-24...24).contains($0.value) })
        else { throw PlaybackError(message: "Invalid SNES render window") }
        let edits = Set(shifts.keys).union(replace).sorted().map { id in
            studio_spc_pitch_edit(note_id: Int32(id), semitones: Int32(shifts[id] ?? 0), mute_original: replace.contains(id) ? 1 : 0)
        }
        let sink = SPCPCMSink(consume: consume)
        let status = data.withUnsafeBytes { input in
            edits.withUnsafeBufferPointer { deltas in
                studio_spc_stream(input.baseAddress, Int32(clamping: input.count), Int32(frames.lowerBound),
                                  Int32(frames.upperBound), deltas.baseAddress, Int32(clamping: deltas.count), muteMask,
                                  Int32(hold?.id ?? -1), hold?.end ?? 0, silenceHold ? 1 : 0,
                                  { context, first, samples, count in
                    guard let context else { return 1 }
                    let sink = Unmanaged<SPCPCMSink>.fromOpaque(context).takeUnretainedValue()
                    do {
                        try Task.checkCancellation()
                        try sink.consume(Int(first), UnsafeBufferPointer(start: samples, count: Int(count)*2))
                        return 0
                    } catch { sink.error = error; return 1 }
                }, Unmanaged.passUnretained(sink).toOpaque())
            }
        }
        if let error = sink.error { throw error }
        if let status { throw PlaybackError(message: String(cString: status)) }
    }

    private static func readSample(_ index: Int, ram: [UInt8], directory: Int) -> SPCSample? {
        func byte(_ address: Int) -> UInt8 { ram[address & 0xffff] }
        func word(_ address: Int) -> Int { Int(byte(address)) | (Int(byte(address + 1)) << 8) }
        let entry = directory + index * 4
        let start = word(entry), loop = word(entry + 2)
        var buffer = Data(), loopOffset: Int?
        for block in 0..<(65536/9) {
            let address = (start + block * 9) & 0xffff
            if address == loop { loopOffset = buffer.count }
            let flags = byte(address)
            for n in 0..<9 { buffer.append(byte(address+n)) }
            if flags & 1 != 0 {
                if flags & 2 != 0 && loopOffset == nil { return nil }
                return SPCSample(id: index, brr: buffer, loopByteOffset: flags & 2 != 0 ? loopOffset : nil)
            }
        }
        return nil
    }
}

private final class SPCPCMSink {
    let consume: (Int, UnsafeBufferPointer<Int16>) throws -> Void
    var error: Error?
    init(consume: @escaping (Int, UnsafeBufferPointer<Int16>) throws -> Void) { self.consume = consume }
}

private final class SPCTraceDecoder {
    private struct Pending {
        let id: Int
        let start: Int64
        let source: Int
        var pitch: [SPCPitchPoint]
    }
    private var registers: [Int]
    private let end: Int64
    private var pending = [Pending?](repeating: nil, count: 8)
    private var notes: [SPCVoiceNote] = []
    private var serial = 0, pitchCount = 0
    private(set) var truncated = false

    init(dsp: [UInt8], end: Int64) {
        registers = dsp.map(Int.init)
        self.end = end
    }
    private func rate(_ voice: Int) -> Int {
        registers[voice * 16 + 2] | ((registers[voice * 16 + 3] & 0x3f) << 8)
    }
    private func close(_ voice: Int, _ time: Int64) {
        if let segment = pending[voice], time > segment.start {
            notes.append(SPCVoiceNote(id: segment.id, voice: voice, source: segment.source,
                                      start: segment.start, end: time, pitch: segment.pitch))
        }
        pending[voice] = nil
    }
    func write(_ clock: Int64, _ address: Int, _ value: Int) {
        let time = min(end, max(0, clock))
        guard time < end else { return }
        registers[address] = value
        if address == 0x4c || address == 0x5c {
            for voice in 0..<8 where value & (1 << voice) != 0 {
                close(voice, time)
                if address == 0x4c {
                    guard serial < 100_000 else { truncated = true; continue }
                    pending[voice] = Pending(id: serial, start: time, source: registers[voice * 16 + 4],
                                             pitch: [.init(clock: time, rate: rate(voice))])
                    serial += 1
                }
            }
        } else if address == 0x6c && value & 0x80 != 0 {
            for voice in 0..<8 { close(voice, time) }
        } else if (address & 0xf) == 2 || (address & 0xf) == 3 {
            let voice = address >> 4
            let newRate = rate(voice)
            guard pending[voice]?.pitch.last?.rate != newRate, pending[voice] != nil else { return }
            guard pitchCount < 600_000 else { truncated = true; return }
            pending[voice]?.pitch.append(.init(clock: time, rate: newRate))
            pitchCount += 1
        }
    }
    func finish() -> [SPCVoiceNote] {
        for voice in 0..<8 { close(voice, end) }
        return notes.sorted { $0.id < $1.id }
    }
}
