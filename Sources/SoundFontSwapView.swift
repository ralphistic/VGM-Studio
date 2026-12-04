import SwiftUI

struct SoundFontSwapView: View {
    @ObservedObject var player: Player
    let ids: Set<Int>
    var spcIDs: Set<Int>? = nil
    var root: Int? = nil
    var onApplied: () -> Void = {}
    @AppStorage("vgm.sf2.presets.v1") private var savedData = Data()
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?
    @State private var applying = false

    var body: some View {
        NavigationStack {
            List {
                let presets = ((try? JSONDecoder().decode([SavedSoundFontPreset].self, from: savedData)) ?? []).filter(\.valid)
                Section("Saved SoundFont presets") {
                    if presets.isEmpty {
                        Text("Import a bank in the SoundFont library and save a named preset first.")
                    }
                    ForEach(presets) { preset in
                        Button(preset.name) {
                            applying = true
                            Task {
                                do {
                                    try await player.applySoundFont(preset, selected: ids, spcIDs: spcIDs, root: root)
                                    onApplied()
                                    dismiss()
                                } catch { issue = error.localizedDescription }
                                applying = false
                            }
                        }.disabled(applying)
                    }
                }
                if applying { ProgressView("Loading preset…") }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .navigationTitle("Assign SoundFont")
            .toolbar { Button("Cancel") { dismiss() }.disabled(applying) }
        }.interactiveDismissDisabled(applying)
    }
}
