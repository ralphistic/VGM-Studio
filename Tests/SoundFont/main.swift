import Foundation
struct PlaybackError: Error { let message: String }
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let presets = try SoundFontBank.presets(in: Data(contentsOf: url))
precondition(presets.map(\.name) == ["Low sine","High sine"])
func waveform(_ preset: SoundFontPreset) throws -> [Int16] {
    try SoundFontSampler.render(bankURL: url, preset: preset, note: 60, gate: 11_025, tail: 441)
}
let notes = try presets.map(waveform)
func crossings(_ pcm: [Int16]) -> Int {
    var count = 0
    for i in 1001..<5000 where pcm[2*i-2] <= 0 && pcm[2*i] > 0 { count += 1 }
    return count
}
for note in notes {
    precondition(note.count == 2 * (11_025 + 441))
    precondition(note.dropFirst(2000).prefix(5000).map { abs(Int($0)) }.max() ?? 0 > 500,
                 "SF2 audition was silent")
}
let a = crossings(notes[0]), b = crossings(notes[1])
precondition(a > 0 && abs(Double(b)/Double(a) - 2) < 0.2,
             "SF2 preset address did not select distinct pitches: \(a) vs \(b)")
print("PASS: SoundFont preset names and actual Apple sampler bank/program audio")
