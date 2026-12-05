import Foundation

/// An interval index for the canvas. Editing/selection order stays the same as the input.
struct RollViewport {
    private struct Span {
        let ordinal: Int
        let start: Double
        let end: Double
    }

    private let spans: [Span]
    private let ends: [Double]
    private let leaves: Int

    init(_ notes: [FMNote]) {
        spans = notes.enumerated().map { ordinal, note in
            let start = Double(note.start + note.offset) / 44_100
            let end = Double(note.end + note.offset + note.resize) / 44_100
            return Span(ordinal: ordinal, start: start, end: max(start, end))
        }.sorted { $0.start == $1.start ? $0.ordinal < $1.ordinal : $0.start < $1.start }
        var width = 1
        while width < spans.count { width *= 2 }
        leaves = width
        var latest = Array(repeating: -Double.infinity, count: width * 2)
        for (i, span) in spans.enumerated() { latest[width + i] = span.end }
        if width > 1 {
            for i in stride(from: width - 1, through: 1, by: -1) {
                latest[i] = max(latest[i * 2], latest[i * 2 + 1])
            }
        }
        ends = latest
    }

    func indices(from start: Double, through end: Double) -> [Int] {
        guard start <= end, let first = spans.first else { return [] }
        if start <= first.start && end >= ends[1] { return Array(spans.indices) }
        var found = [Int]()
        func visit(_ node: Int, _ lo: Int, _ hi: Int) {
            guard lo < spans.count, ends[node] >= start, spans[lo].start <= end else { return }
            if hi - lo == 1 {
                found.append(spans[lo].ordinal)
            } else {
                let split = (lo + hi) / 2
                visit(node * 2, lo, split)
                visit(node * 2 + 1, split, hi)
            }
        }
        visit(1, 0, leaves)
        return found.sorted()
    }
}
