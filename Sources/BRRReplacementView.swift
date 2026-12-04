import SwiftUI
import AVFoundation

struct BRRReplacementView: View {
    let player: Player
    let ids: Set<Int>
    @AppStorage("vgm.brr.library.v1") private var savedBRR = Data()
    @Environment(\.dismiss) private var dismiss
    @State private var instrument: BRRInstrument?
    @State private var audio: AVAudioPlayer?
    @State private var result: StudioShare?
    @State private var share: StudioShare?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section("SNES instrument") {
                    let library = BRRInstrument.library(savedBRR)
                    if library.isEmpty {
                        Text("Open an SPC, find a sample under SNES voices, and tap Save instrument.")
                    } else {
                        Menu(instrument?.name ?? "Choose a saved BRR sample") {
                            ForEach(library) { sample in
                                Button(sample.name) { instrument = sample; result = nil; audio?.stop() }
                            }
                        }.disabled(busy)
                        if instrument != nil {
                            Stepper("Root MIDI note: \(instrument?.root ?? 60)", value: Binding(get: {
                                instrument?.root ?? 60
                            }, set: { value in instrument?.root = value; result = nil; audio?.stop() }), in: 0...127)
                            .disabled(busy)
                        }
                    }
                }
                Section("Full arrangement preview") {
                    Text("The selected Genesis FM notes are replaced in this preview. The rest of the mix stays in place. Choose Apply to keep this swap when you save the project.").font(.caption)
                    Button("Render and play") { Task { await makePreview() } }.disabled(instrument == nil || busy)
                    if audio != nil { Button("Stop") { audio?.stop() } }
                    if let result {
                        Button("Share replacement WAV") { share = result }
                        Button("Apply to arrangement") {
                            guard let instrument else { return }
                            let chosen = Set(player.editedNotes.filter { (0..<6).contains($0.channel) && ids.contains($0.id) }.map(\.id))
                            player.brrAssignment = StudioBRRAssignment(ids: chosen, instrument: instrument)
                            audio?.stop()
                            dismiss()
                        }
                    }
                    if busy { ProgressView("Rendering replacement…") }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("SNES instrument swap")
            .toolbar { Button("Done") { dismiss() } }
        }
        .onDisappear { audio?.stop() }
        .sheet(item: $share) { item in StudioShareSheet(url: item.url) }
    }

    @MainActor private func makePreview() async {
        guard let instrument, !busy else { return }
        error = nil; busy = true
        defer { busy = false }
        do {
            let preview: StudioShare
            if let result { preview = result }
            else { preview = try await player.exportBRRReplacement(instrument: instrument, selected: ids); result = preview }
            player.stop()
            audio?.stop()
            let next = try AVAudioPlayer(contentsOf: preview.url)
            guard next.play() else { throw PlaybackError(message: "Replacement audio could not play") }
            audio = next
        } catch { self.error = error.localizedDescription }
    }
}
