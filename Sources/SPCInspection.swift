import SwiftUI
import Foundation

/// Shows captured register-derived events, not yet resynthesized notes.
struct SPCInspection: View {
    @ObservedObject var player: Player
    @State private var result: SPCAnalysis?
    @State private var issue: String?
    @State private var selectedVoice = 0
    @State private var share: StudioShare?

    var body: some View {
        List {
            if let result {
                Section("DSP trace") {
                    Text("\(result.notes.count) key-on events across \(String(format: "%.1f", result.seconds)) seconds")
                    if result.truncated { Text("Event limit reached; some events are not shown.") }
                    Text("Pitches are relative to each sample. The trace is read-only.").font(.caption).foregroundStyle(.secondary)
                    Picker("Voice", selection: $selectedVoice) {
                        ForEach(0..<8) { index in Text("Voice \(index + 1)").tag(index) }
                    }
                    let notes = result.notes.filter { $0.voice == selectedVoice }
                    if notes.isEmpty { Text("No new key-ons on this voice") }
                    else { voiceRoll(notes, seconds: result.seconds) }
                }
                Section("BRR samples") {
                    Text("Raw samples from the SPC’s starting memory. Banks loaded later may differ.").font(.caption).foregroundStyle(.secondary)
                    if result.samples.isEmpty { Text("No complete samples found") }
                    ForEach(result.samples) { sample in
                        Button {
                            do { share = try prepareSample(sample) }
                            catch { issue = error.localizedDescription }
                        } label: {
                            VStack(alignment: .leading) {
                                Label("Share sample \(sample.id)", systemImage: "square.and.arrow.up")
                                let count = (sample.brr.count / 9) * 16
                                let loop = sample.loopByteOffset.map { "loop starts at sample \($0 / 9 * 16)" } ?? "one-shot"
                                Text("\(count) samples · \(loop)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else if issue == nil {
                ProgressView("Tracing the SNES sound chip…")
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }
        .navigationTitle("SNES voices")
        .sheet(item: $share) { item in StudioShareSheet(url: item.url) }
        .task {
            guard result == nil, issue == nil else { return }
            do { result = try await player.inspectSPC() }
            catch { issue = error.localizedDescription }
        }
    }

    private func voiceRoll(_ notes: [SPCVoiceNote], seconds: Double) -> some View {
        let rateValues = notes.flatMap { $0.pitch.map { $0.rate } }
        let low = log2(Double(max(1, rateValues.min() ?? 1)))
        let high = log2(Double(max(1, rateValues.max() ?? 1)))
        return Canvas { context, size in
            let end = max(1, seconds * SPCAnalysis.clockRate)
            func x(_ clock: Int64) -> CGFloat { CGFloat(Double(clock)/end) * size.width }
            func y(_ rate: Int) -> CGFloat {
                let fraction = (log2(Double(max(1, rate))) - low) / max(high - low, 0.1)
                return 12 + CGFloat(1 - fraction) * (size.height - 24)
            }
            for note in notes {
                var path = Path()
                for (i, point) in note.pitch.enumerated() {
                    if i == 0 { path.move(to: CGPoint(x: x(point.clock), y: y(point.rate))) }
                    else { path.addLine(to: CGPoint(x: x(point.clock), y: y(point.rate))) }
                }
                let last = note.pitch.last?.rate ?? 0
                path.addLine(to: CGPoint(x: max(x(note.start) + 1, x(note.end)), y: y(last)))
                context.stroke(path, with: .color(.teal), lineWidth: 2)
            }
        }
        .frame(height: 100)
        .background(.quaternary)
        .accessibilityLabel("Relative sample pitch over time")
    }

    private func prepareSample(_ sample: SPCSample) throws -> StudioShare {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent("SNES sample \(sample.id).brr")
        do { try sample.brr.write(to: url, options: .atomic); return StudioShare(url: url) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
    }
}
