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
    @State private var editing: BRRInstrument?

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
                        if let entry = instrument {
                            Button("Edit saved instrument") { editing = entry }.disabled(busy)
                            Stepper("Root MIDI note: \(instrument?.root ?? 60)", value: Binding(get: {
                                instrument?.root ?? 60
                            }, set: { value in instrument?.root = value; result = nil; audio?.stop() }), in: 0...127)
                            .disabled(busy)
                        }
                    }
                }
                Section("Full arrangement preview") {
                    Text("This swap only changes the selected FM notes. Existing swaps elsewhere stay in the mix and in the project.").font(.caption)
                    Button("Render and play") { Task { await makePreview() } }.disabled(instrument == nil || busy)
                    if audio != nil { Button("Stop") { audio?.stop() } }
                    if let result {
                        Button("Share replacement WAV") { share = result }
                        Button("Apply to arrangement") {
                            guard let instrument else { return }
                            do {
                                player.applyBRRGroups(try player.proposedBRRGroups(instrument: instrument, selected: ids))
                                audio?.stop()
                                dismiss()
                            } catch { self.error = error.localizedDescription }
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
        .sheet(item: $editing) { entry in
            BRRInstrumentEditor(instrument: entry, beforePreview: { player.stop(); audio?.stop() }) { edited in
                var library = BRRInstrument.library(savedBRR)
                guard let index = library.firstIndex(where: { $0.id == edited.id }) else {
                    throw PlaybackError(message: "This instrument is no longer in the library")
                }
                library[index] = edited
                savedBRR = try JSONEncoder().encode(library)
                instrument = edited
                result = nil
                audio?.stop()
            }
        }
    }

    @MainActor private func makePreview() async {
        guard let instrument, !busy else { return }
        error = nil; busy = true
        defer { busy = false }
        do {
            let preview: StudioShare
            if let result { preview = result }
            else {
                let groups = try player.proposedBRRGroups(instrument: instrument, selected: ids)
                preview = try await player.exportBRRReplacement(groups: groups)
                result = preview
            }
            player.stop()
            audio?.stop()
            let next = try AVAudioPlayer(contentsOf: preview.url)
            guard next.play() else { throw PlaybackError(message: "Replacement audio could not play") }
            audio = next
        } catch { self.error = error.localizedDescription }
    }
}
