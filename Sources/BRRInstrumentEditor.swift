import AVFoundation
import SwiftUI

struct BRRInstrumentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var instrument: BRRInstrument
    @State private var shape: BRRShape
    @State private var audio: AVAudioPlayer?
    @State private var previewURL: URL?
    @State private var previewing = false
    @State private var error: String?
    let onSave: (BRRInstrument) throws -> Void
    let beforePreview: () -> Void

    init(instrument: BRRInstrument, beforePreview: @escaping () -> Void,
         onSave: @escaping (BRRInstrument) throws -> Void) {
        _instrument = State(initialValue: instrument)
        _shape = State(initialValue: instrument.editableShape)
        self.beforePreview = beforePreview
        self.onSave = onSave
    }

    private var edited: BRRInstrument {
        var result = instrument
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // A rename by itself does not change how older library entries sound.
        let defaults = BRRShape(startBlock: 0, endBlock: instrument.brr.count / 9)
        result.shape = shape == defaults ? nil : shape
        return result
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Instrument") {
                    TextField("Instrument name", text: $instrument.name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("brr.name")
                    Stepper("Root MIDI note: \(instrument.root)", value: $instrument.root, in: 0...127)
                }
                Section("Sample trim") {
                    let last = instrument.brr.count / 9
                    Text("Keep samples \(shape.startBlock * 16)–\(shape.endBlock * 16) of \(last * 16)")
                        .font(.caption.monospacedDigit())
                    if last > 1 {
                        slider("Start", value: $shape.startBlock, bounds: 0...(last - 1),
                               id: "brr.start") { value in
                            shape.startBlock = min(value, shape.endBlock - 1)
                        }
                        slider("End", value: $shape.endBlock, bounds: 1...last, id: "brr.end") { value in
                            shape.endBlock = max(value, shape.startBlock + 1)
                        }
                    }
                    if let loop = instrument.loopByteOffset {
                        let retained = (shape.startBlock..<shape.endBlock).contains(loop / 9)
                        Text(retained ? "Original loop retained" : "Loop trimmed out. This sample plays once.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Handles snap to the SNES chip’s 16-sample blocks. Your original sample stays intact.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("ADSR envelope") {
                    slider("Attack", value: $shape.attackMS, bounds: 0...500, unit: " ms", id: "brr.attack")
                    slider("Decay", value: $shape.decayMS, bounds: 0...500, unit: " ms", id: "brr.decay")
                    slider("Sustain", value: $shape.sustainPercent, bounds: 0...100, unit: "%", id: "brr.sustain")
                    slider("Release", value: $shape.releaseMS, bounds: 0...500, unit: " ms", id: "brr.release")
                    Button("Reset shaping") {
                        shape = BRRShape(startBlock: 0, endBlock: instrument.brr.count / 9)
                    }
                }
                Section {
                    Button("Play test note") { Task { await preview() } }
                        .disabled(!edited.valid || previewing)
                    if audio != nil { Button("Stop preview") { clearPreview() } }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Edit SNES instrument")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try onSave(edited); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                    .disabled(!edited.valid || previewing)
                    .accessibilityIdentifier("brr.save")
                }
            }
            .disabled(previewing)
        }
        .interactiveDismissDisabled(previewing)
        .onDisappear { clearPreview() }
    }

    private func slider(_ label: String, value: Binding<Int>, bounds: ClosedRange<Int>,
                        unit: String = "", id: String, set: ((Int) -> Void)? = nil) -> some View {
        let double = Binding<Double>(get: { Double(value.wrappedValue) }, set: { new in
            let rounded = Int(new.rounded())
            if let set { set(rounded) } else { value.wrappedValue = rounded }
        })
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(label): \(value.wrappedValue)\(unit)").font(.caption.monospacedDigit())
            Slider(value: double, in: Double(bounds.lowerBound)...Double(bounds.upperBound), step: 1)
                .accessibilityLabel(label)
                .accessibilityValue("\(value.wrappedValue)\(unit)")
                .accessibilityIdentifier(id)
        }
    }

    @MainActor private func preview() async {
        let sample = edited
        guard !previewing else { return }
        previewing = true
        defer { previewing = false }
        clearPreview()
        error = nil
        do {
            let pcm = try await Task.detached(priority: .userInitiated) {
                try sample.voice(midi: Double(sample.root), duration: 0.65)
            }.value
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            previewURL = url
            try writeSNESWAV(pcm, to: url)
            beforePreview()
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            guard player.play() else { throw PlaybackError(message: "Unable to play this sample") }
            audio = player
        } catch { self.error = error.localizedDescription; clearPreview() }
    }

    private func clearPreview() {
        audio?.stop()
        audio = nil
        if let previewURL { try? FileManager.default.removeItem(at: previewURL) }
        previewURL = nil
    }
}
