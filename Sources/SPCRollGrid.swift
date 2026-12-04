import Foundation

/// SNES DSP rates represent ratios to the source sample's nominal pitch (4096),
/// not absolute MIDI notes. A grid row is still exactly one musical semitone.
struct SPCRollGrid: Equatable {
    static let plotHeight = 156.0
    static let verticalPad = 8.0
    static let labelWidth = 30.0
    let low: Int
    let high: Int

    enum Axis: Equatable { case time, pitch }
    enum Edit: Equatable { case time(Int), pitch(Int) }

    init(pitches: [Double], focus: Int? = nil) {
        if let focus {
            low = focus - 6
            high = focus + 6
        } else {
            let first = Int(floor(pitches.min() ?? 0))
            let last = Int(ceil(pitches.max() ?? 0))
            let middle = (first + last) / 2
            low = min(first - 2, middle - 6)
            high = max(last + 2, middle + 6)
        }
    }

    var rowHeight: Double { (Self.plotHeight-2*Self.verticalPad)/Double(high-low) }
    var rows: ClosedRange<Int> { low...high }
    func y(_ pitch: Double) -> Double { Self.verticalPad+(Double(high)-pitch)*rowHeight }

    static func pitch(rate: Int, shift: Int = 0) -> Double {
        let scale = max(1, min(Double(0x3fff),Double(max(1,rate))*pow(2,Double(shift)/12)))
        return 12*log2(scale/4096)
    }

    static func axis(x: Double, y: Double) -> Axis? {
        let dx=abs(x), dy=abs(y)
        if dx > dy * 1.25 { return .time }
        if dy > dx * 1.25 { return .pitch }
        return nil
    }

    func edit(axis: Axis, dx: Double, dy: Double, framesPerPoint: Double, initialShift: Int) -> Edit {
        switch axis {
        case .time: return .time(Int((dx*framesPerPoint).rounded()))
        case .pitch:
            let steps = Int((-dy/rowHeight).rounded())
            return .pitch(min(24,max(-24,initialShift+steps))-initialShift)
        }
    }

    static func frame(at x: Double, width: Double, origin: Int, visibleFrames: Int) -> Int {
        let inner = max(1,width-labelWidth)
        let fraction = min(1,max(0,(x-labelWidth)/inner))
        return origin+Int((fraction*Double(visibleFrames)).rounded())
    }
}
