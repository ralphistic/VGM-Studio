import Foundation

/// Small original three-voice score. Constructed entirely from fixed notes and chip settings.
enum StudioDemo {
    static let title = "After Hours"
    static func make() throws -> Data {
        let step = 11_025  // 120 BPM eighth notes
        let renderer = FMScore(notes: [], clock: 7_670_453, duration: step * 34)
        let blank = try renderer.audition(channel: 0, edited: [])
        func patch(_ multiplier: Int, _ level: Int, _ attack: Int, _ release: Int) -> [Int] {
            [1,multiplier,1,1, 127,127,127,level, 31,31,31,attack,
             0,0,0,10, 0,0,0,3, 15,15,15,0x46 | release, 0,0,0,0, 7,0]
        }
        let lead = patch(2, 18, 27, 3)
        let bass = patch(1, 25, 31, 3)
        let echo = patch(1, 33, 23, 1)
        let melody: [Int?] = [
            72,nil,75,77,79,nil,77,75, 70,nil,72,75,77,nil,75,72,
            68,nil,72,75,80,nil,79,75, 74,nil,77,79,82,79,77,72
        ]
        let roots = [48,46,44,43]
        var notes: [FMNote] = []
        func add(_ channel: Int, _ tick: Int, _ pitch: Int, _ length: Int, _ tone: [Int]) {
            notes.append(FMNote(id: notes.count, channel: channel, start: tick * step,
                                end: tick * step + length, pitch: Double(pitch), patch: tone))
        }
        for (tick,pitch) in melody.enumerated() {
            guard let pitch else { continue }
            add(0,tick,pitch,step * 4 / 5,lead)
        }
        for (index,root) in roots.enumerated() {
            for (tick,pitch) in [root,root+12,root+7,root+12].enumerated() {
                add(1,index * 8 + tick * 2,pitch,step * 6 / 5,bass)
            }
            for tick in [1,3,5,7] {
                add(2,index*8 + tick,root + (tick == 5 ? 19 : 24),step / 2,echo)
            }
        }
        return try renderer.arrangement(source: blank, edited: notes)
    }
}
