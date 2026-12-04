import SwiftUI
import Foundation
import AVFoundation

/// Chip-derived preview with native pitch edits for captured SNES key-ons.
struct SPCInspection: View {
    private enum SwapScope: String, CaseIterable, Identifiable {
        case note = "Note", phrase = "Phrase", voice = "Voice"
        var id: Self { self }
    }
    @ObservedObject var player: Player
    @State private var result: SPCAnalysis?
    @State private var issue: String?
    @State private var selectedVoice = 0
    @State private var timelineZoom = 0
    @State private var timelineStart = 0.0
    @State private var share: StudioShare?
    @State private var selected: SPCVoiceNote?
    @GestureState private var dragPixels: CGFloat = 0
    private var timing: [Int:SPCTimingEdit] { player.spcTiming }
    private var hasEdits: Bool { !shifts.isEmpty || !timing.isEmpty || !player.fmGroups.isEmpty }
    private var fmIDs: Set<Int> { player.fmGroups.reduce(into: Set<Int>()) { $0.formUnion($1.ids) } }
    @State private var scope = SwapScope.note
    @State private var phraseStart: Int?
    @State private var swapRoot = 60
    private var shifts: [Int:Int] { player.spcShifts }
    @State private var editedAudio: AVAudioPlayer?
    @State private var export: StudioShare?
    @State private var rendering = false
    @AppStorage("vgm.brr.library.v1") private var savedBRR = Data()
    @AppStorage("vgm.fm.library.v1") private var savedFM = Data()
    @State private var sampleSaved: String?

    private func save(_ sample: SPCSample) {
        let instrument = BRRInstrument(name: "\(player.filename) · Sample \(sample.id)", brr: sample.brr, loopByteOffset: sample.loopByteOffset)
        guard instrument.valid else { issue = "This sample cannot fit in the replacement synth"; return }
        var library = BRRInstrument.library(savedBRR)
        guard !library.contains(where: { $0.brr == instrument.brr && $0.loopByteOffset == instrument.loopByteOffset })
        else { sampleSaved = "That sample is already in your library"; return }
        guard library.count < 40 else { issue = "The BRR library is full"; return }
        do {
            library.append(instrument)
            savedBRR = try JSONEncoder().encode(library)
            sampleSaved = "Saved sample \(sample.id) to the instrument library"
        } catch { issue = error.localizedDescription }
    }

    private func transpose(_ delta: Int) {
        guard let selected else { return }
        let shift = min(24, max(-24, (shifts[selected.id] ?? 0) + delta))
        if shift == 0 { player.spcShifts.removeValue(forKey: selected.id) }
        else { player.spcShifts[selected.id] = shift }
        editedAudio?.stop()
        export = nil
    }

    private func retime(_ note: SPCVoiceNote, move: Int = 0, resize: Int = 0) {
        guard let result, !fmIDs.contains(note.id) else { return }
        let edit = (timing[note.id] ?? SPCTimingEdit()).updated(note, frames: Int(result.seconds * 32000), move: move, resize: resize)
        guard timing[note.id] != nil || edit.isIdentity || timing.count < SPCTimingEdit.maxEdits else {
            issue = "Use up to eight timing edits in this preview."
            return
        }
        if edit.isIdentity { player.spcTiming.removeValue(forKey: note.id) }
        else { player.spcTiming[note.id] = edit }
        issue = nil
        editedAudio?.stop()
        export = nil
    }

    @ViewBuilder private func noteTimingControls(_ note: SPCVoiceNote, frames: Int) -> some View {
        let bounds = (timing[note.id] ?? SPCTimingEdit()).bounds(note, frames: frames)
        Text(String(format: "Start %.3fs · Length %.3fs", Double(bounds.lowerBound)/32000, Double(bounds.count)/32000))
            .font(.caption.monospacedDigit())
        if fmIDs.contains(note.id) {
            Text("Clear this note’s FM swap to edit its timing.").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack {
                Button("Earlier") { retime(note, move: -800) }.accessibilityLabel("Move 25 milliseconds earlier")
                Button("Later") { retime(note, move: 800) }.accessibilityLabel("Move 25 milliseconds later")
                Spacer()
                Button("Trim") { retime(note, resize: -800) }.accessibilityLabel("Shorten by 25 milliseconds")
                Button("Lengthen") { retime(note, resize: 800) }
                    .accessibilityLabel("Lengthen by 25 milliseconds")
            }.buttonStyle(.borderless).disabled(rendering)
            if timing[note.id] != nil {
                Button("Reset timing") {
                    player.spcTiming.removeValue(forKey: note.id)
                    export = nil; editedAudio?.stop()
                }.disabled(rendering)
            }
        }
    }

    @MainActor private func preview(play: Bool) async {
        guard !rendering else { return }
        rendering = true
        defer { rendering = false }
        do {
            let rendered: StudioShare
            if let export { rendered = export }
            else {
                rendered = try await player.exportSPCPreview(analysis: result)
                export = rendered
            }
            if play {
                player.stop()
                editedAudio?.stop()
                let audio = try AVAudioPlayer(contentsOf: rendered.url)
                guard audio.play() else { throw PlaybackError(message: "Unable to play the edited preview") }
                editedAudio = audio
            } else { share = rendered }
        } catch { issue = error.localizedDescription }
    }

    var body: some View {
        List {
            if let result {
                traceSection(result)
                previewSection
                sampleSection(result)
            } else if issue == nil {
                ProgressView("Tracing the SNES sound chip…")
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }
        .navigationTitle("SNES voices")
        .sheet(item: $share) { item in StudioShareSheet(url: item.url) }
        .onDisappear { editedAudio?.stop() }
        .onChange(of: selectedVoice) { _, _ in selected = nil; phraseStart = nil }
        .task {
            guard result == nil, issue == nil else { return }
            do { result = try await player.inspectSPC() }
            catch { issue = error.localizedDescription }
        }
    }

    private func traceSection(_ result: SPCAnalysis) -> some View {
        Section("DSP trace") {
            Text("\(result.notes.count) key-on events across \(String(format: "%.1f", result.seconds)) seconds")
            if result.truncated { Text("Event limit reached; some events are not shown.") }
            Text("Tap to select. Drag to move, or use the length controls below. Only looping samples can sustain past their original ending.").font(.caption).foregroundStyle(.secondary)
            Picker("Voice", selection: $selectedVoice) {
                ForEach(0..<8) { index in Text("Voice \(index + 1)").tag(index) }
            }
            Picker("Timeline view", selection: $timelineZoom) {
                Text("Full").tag(0)
                Text("30 sec").tag(30)
                Text("15 sec").tag(15)
            }.pickerStyle(.segmented)
            if timelineZoom > 0, result.seconds > Double(timelineZoom) {
                let limit = result.seconds - Double(timelineZoom)
                Slider(value: Binding(get: { min(timelineStart, limit) }, set: { timelineStart = $0 }), in: 0...limit)
                    .accessibilityLabel("Timeline start")
                Text(String(format: "%.1f–%.1f s", min(timelineStart,limit), min(timelineStart,limit)+Double(timelineZoom)))
                    .font(.caption.monospacedDigit())
            }
            let notes = result.notes.filter { $0.voice == selectedVoice }
            if notes.isEmpty { Text("No new key-ons on this voice") }
            else { voiceRoll(notes, seconds: result.seconds) }
            if let selected, selected.voice == selectedVoice {
                HStack {
                    Text(String(format: "Pitch %+d st", shifts[selected.id] ?? 0)).monospacedDigit()
                    Spacer()
                    Button("−1") { transpose(-1) }.accessibilityLabel("Transpose down one semitone")
                    Button("+1") { transpose(1) }.accessibilityLabel("Transpose up one semitone")
                }.buttonStyle(.borderless).disabled(rendering)
                noteTimingControls(selected, frames: Int(result.seconds * 32000))
            }
        }
    }

    private var previewSection: some View {
        Section("Edited preview") {
            if let result { fmSwapControls(result) }
            Button("Play edited preview") { Task { await preview(play: true) } }.disabled(!hasEdits || rendering)
            if editedAudio != nil { Button("Stop edited preview") { editedAudio?.stop() } }
            Button("Export edited WAV") { Task { await preview(play: false) } }.disabled(!hasEdits || rendering)
            Button("Save editable project") {
                Task {
                    do { share = try await player.saveSPCProject() }
                    catch { issue = error.localizedDescription }
                }
            }.disabled(rendering)
            if rendering { ProgressView("Rendering the edited SPC…") }
        }
    }

    private func scopedNotes(_ notes: [SPCVoiceNote]) -> [SPCVoiceNote] {
        let voice = notes.filter { $0.voice == selectedVoice }
        switch scope {
        case .voice: return voice
        case .note:
            guard let selected, selected.voice == selectedVoice else { return [] }
            return [selected]
        case .phrase:
            guard let phraseStart, let selected, selected.voice == selectedVoice else { return [] }
            let range = min(phraseStart, selected.id)...max(phraseStart, selected.id)
            return voice.filter { range.contains($0.id) }
        }
    }

    private func changeSwaps(_ groups: [StudioFMGroup]) {
        guard StudioFMGroup.checkedIDs(groups) != nil else {
            issue = "Use up to 128 swap groups and 4,096 swapped SNES notes."
            return
        }
        player.fmGroups = groups
        export = nil
        editedAudio?.stop()
        issue = nil
    }

    @ViewBuilder private func fmSwapControls(_ result: SPCAnalysis) -> some View {
        let patches = ((try? JSONDecoder().decode([FMInstrument].self, from: savedFM)) ?? []).filter(\.valid)
        let target = scopedNotes(result.notes)
        let eligible = Set(target.filter { timing[$0.id] == nil && ($0.pitch.first?.rate ?? 0) > 0 }.map(\.id))
        let existing = Set(target.map(\.id)).intersection(fmIDs)
        Picker("Swap scope", selection: $scope) {
            ForEach(SwapScope.allCases) { option in Text(option.rawValue).tag(option) }
        }.pickerStyle(.segmented).disabled(rendering)
        if scope == .phrase {
            Button(phraseStart == nil ? "Mark selected note as phrase start" : "Reset phrase start to selected note") {
                phraseStart = selected?.id
            }.disabled(selected == nil || rendering)
            Text(phraseStart == nil ? "Select the first note, then mark it." : "Now tap the phrase’s last note.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if scope == .note, target.isEmpty { Text("Select a note above to swap it.").font(.caption) }
        Stepper("Sample root MIDI: \(swapRoot)", value: $swapRoot, in: 0...127).disabled(rendering)
        Menu("Apply Genesis FM to \(eligible.count) note(s)") {
            if patches.isEmpty { Text("Save an instrument from a Genesis song first") }
            ForEach(patches) { patch in
                Button(patch.name) {
                    let group = StudioFMGroup(ids: eligible, instrument: patch, root: swapRoot)
                    changeSwaps(StudioFMGroup.applying(group, to: player.fmGroups))
                }
            }
        }.disabled(eligible.isEmpty || rendering)
        if target.count > eligible.count {
            Text("Notes with timing edits or no starting pitch are skipped.").font(.caption).foregroundStyle(.secondary)
        }
        if !existing.isEmpty {
            Button("Clear swaps in this selection") {
                changeSwaps(StudioFMGroup.removing(existing, from: player.fmGroups))
            }.disabled(rendering)
        }
        if !fmIDs.isEmpty {
            Text("\(fmIDs.count) notes have Genesis instruments. Purple shows swapped notes.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Clear all Genesis swaps", role: .destructive) { changeSwaps([]) }.disabled(rendering)
        }
    }

    private func sampleSection(_ result: SPCAnalysis) -> some View {
        Section("BRR samples") {
            Text("Raw samples from the SPC’s starting memory. Banks loaded later may differ.").font(.caption).foregroundStyle(.secondary)
            if result.samples.isEmpty { Text("No complete samples found") }
            if let sampleSaved { Text(sampleSaved).foregroundStyle(.secondary) }
            ForEach(result.samples) { sample in
                Menu {
                    Button("Save instrument") { save(sample) }
                    Button("Share raw BRR") {

                    do { share = try prepareSample(sample) }
                    catch { issue = error.localizedDescription }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Label("Sample \(sample.id)", systemImage: "waveform")
                        let count = (sample.brr.count / 9) * 16
                        let loop = sample.loopByteOffset.map { "loop starts at sample \($0 / 9 * 16)" } ?? "one-shot"
                        Text("\(count) samples · \(loop)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func voiceRoll(_ notes: [SPCVoiceNote], seconds: Double) -> some View {
        func tuned(_ rate: Int, note: SPCVoiceNote) -> Int {
            min(0x3fff, Int((Double(rate) * pow(2, Double(shifts[note.id] ?? 0) / 12)).rounded()))
        }
        let rateValues = notes.flatMap { note in note.pitch.map { tuned($0.rate, note: note) } }
        let low = log2(Double(max(1, rateValues.min() ?? 1)))
        let high = log2(Double(max(1, rateValues.max() ?? 1)))
        let frames = max(1, Int(seconds * 32000))
        let shown = timelineZoom > 0 ? min(frames,timelineZoom*32000) : frames
        let origin = min(frames-shown,max(0,Int(timelineStart*32000)))
        let swapped = fmIDs
        return Canvas { context, size in
            func x(_ frame: Int) -> CGFloat { CGFloat(frame-origin) / CGFloat(shown) * size.width }
            func y(_ rate: Int) -> CGFloat {
                let fraction = (log2(Double(max(1, rate))) - low) / max(high - low, 0.1)
                return 12 + CGFloat(1 - fraction) * (size.height - 24)
            }
            for note in notes {
                let edit = timing[note.id] ?? SPCTimingEdit()
                let original = SPCTimingEdit.original(note, frames: frames)
                let drag = note.id == selected?.id ? Int((Double(dragPixels / max(1, size.width)) * Double(shown)).rounded()) : 0
                let span = edit.updated(note, frames: frames, move: drag).bounds(note, frames: frames)
                guard span.lowerBound < origin+shown, span.upperBound > origin else { continue }
                var path = Path()
                var last = note.pitch.first?.rate ?? 0
                path.move(to: CGPoint(x: x(span.lowerBound), y: y(tuned(last, note: note))))
                for point in note.pitch.dropFirst() {
                    let local = Int(point.clock / 32) - original.lowerBound
                    if local >= span.count { break }
                    last = point.rate
                    path.addLine(to: CGPoint(x: x(span.lowerBound + local), y: y(tuned(last, note: note))))
                }
                path.addLine(to: CGPoint(x: max(x(span.lowerBound) + 1, x(span.upperBound)), y: y(tuned(last, note: note))))
                context.stroke(path, with: .color(selected?.id == note.id ? .yellow : swapped.contains(note.id) ? .purple : .teal), lineWidth: selected?.id == note.id ? 3 : 2)
            }
        }
        .frame(height: 100)
        .overlay {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                let tolerance = max(1, Int(8 / width * CGFloat(shown)))
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(timingGesture(notes, frames: frames, origin: origin, shown: shown, width: width, tolerance: tolerance))
            }
        }
        .background(.quaternary)
        .clipped()
        .accessibilityLabel("Relative sample pitch over time")
    }

    private func timingGesture(_ notes: [SPCVoiceNote], frames: Int, origin: Int, shown: Int, width: CGFloat, tolerance: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
        .updating($dragPixels) { event, offset, _ in
            guard !rendering, let selected, selected.voice == selectedVoice, !fmIDs.contains(selected.id),
                  abs(event.translation.width) > abs(event.translation.height) * 1.5 else { return }
            let span = (timing[selected.id] ?? SPCTimingEdit()).bounds(selected, frames: frames)
            let start = origin + Int(event.startLocation.x / width * CGFloat(shown))
            if start >= span.lowerBound - tolerance && start <= span.upperBound + tolerance {
                offset = event.translation.width
            }
        }
        .onEnded { event in
            guard !rendering else { return }
            let start = origin + Int(event.startLocation.x / width * CGFloat(shown))
            if abs(event.translation.width) > 4, abs(event.translation.width) > abs(event.translation.height) * 1.5,
               let selected, selected.voice == selectedVoice {
                let span = (timing[selected.id] ?? SPCTimingEdit()).bounds(selected, frames: frames)
                if start >= span.lowerBound - tolerance && start <= span.upperBound + tolerance {
                    retime(selected, move: Int(event.translation.width / width * CGFloat(shown)))
                }
                return
            }
            guard abs(event.translation.height) < 5 else { return }
            func span(_ note: SPCVoiceNote) -> Range<Int> {
                (timing[note.id] ?? SPCTimingEdit()).bounds(note, frames: frames)
            }
            selected = notes.last { span($0).contains(start) }
                ?? notes.min { abs(span($0).lowerBound - start) < abs(span($1).lowerBound - start) }
        }
    }

    private func prepareSample(_ sample: SPCSample) throws -> StudioShare {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent("SNES sample \(sample.id).brr")
        do { try sample.brr.write(to: url, options: .atomic); return StudioShare(url: url) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
    }
}
