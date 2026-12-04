import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ImportedSoundFont: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let presets: [SoundFontPreset]

    static func folder() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let url = base.appendingPathComponent("SoundFont Banks", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func file(_ id: UUID) throws -> URL { try folder().appendingPathComponent(id.uuidString + ".sf2") }

    static func importFile(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let fileSize, fileSize > 0, fileSize <= SoundFontBank.maxBytes else {
            throw PlaybackError(message: "Use a SoundFont bank no larger than 48 MB")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let presets = try SoundFontBank.presets(in: data)
        let bank = Self(id: UUID(), name: String(url.deletingPathExtension().lastPathComponent.prefix(100)),
                        presets: presets)
        try data.write(to: file(bank.id), options: .atomic)
        return bank
    }
}

struct SoundFontLibraryView: View {
    let beforePlay: () -> Void
    @AppStorage("vgm.sf2.banks.v1") private var bankData = Data()
    @AppStorage("vgm.sf2.presets.v1") private var presetData = Data()
    @State private var bank: ImportedSoundFont?
    @State private var editing: SavedSoundFontPreset?
    @State private var pendingName: SavedSoundFontPreset?
    @State private var alias = ""
    @State private var picker = false
    @State private var busy = false
    @State private var problem: String?
    @State private var audio: AVAudioPlayer?

    private var banks: [ImportedSoundFont] {
        (try? JSONDecoder().decode([ImportedSoundFont].self, from: bankData)) ?? []
    }
    private var saved: [SavedSoundFontPreset] {
        ((try? JSONDecoder().decode([SavedSoundFontPreset].self, from: presetData)) ?? []).filter(\.valid)
    }
    private var sf2Type: UTType { UTType(filenameExtension: "sf2") ?? .data }

    var body: some View {
        List {
            Section("SoundFont banks") {
                Button("Import SoundFont (.sf2)") { picker = true }.disabled(busy || banks.count >= 8)
                if banks.count >= 8 { Text("The eight-bank library is full.").font(.caption) }
                ForEach(banks) { entry in
                    Button(entry.name) { bank = entry }.disabled(busy)
                }
            }
            Section("Saved presets") {
                if saved.isEmpty { Text("Choose a preset from an imported bank and name it.").font(.caption) }
                ForEach(saved) { entry in
                    HStack {
                        Button(entry.name) { beginName(entry) }.disabled(busy)
                        Spacer()
                        Button { Task { await play(entry) } } label: { Image(systemName: "play.circle") }
                            .accessibilityLabel("Audition \(entry.name)").disabled(busy)
                    }.buttonStyle(.borderless)
                }
            }
            if audio != nil { Button("Stop audition") { audio?.stop(); audio = nil } }
            if busy { ProgressView() }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .navigationTitle("SoundFont library")
        .fileImporter(isPresented: $picker, allowedContentTypes: [sf2Type]) { result in
            switch result {
            case .success(let url): Task { await add(url) }
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .sheet(item: $bank, onDismiss: {
            if let pendingName { beginName(pendingName); self.pendingName = nil }
        }) { entry in
            NavigationStack {
                List(entry.presets) { preset in
                    Button {
                        pendingName = SavedSoundFontPreset(bankID: entry.id, preset: preset, name: preset.name)
                        bank = nil
                    } label: {
                        VStack(alignment: .leading) {
                            Text(preset.name)
                            Text("Bank \(preset.bank) · Program \(preset.program)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.navigationTitle(entry.name)
                .toolbar { Button("Done") { bank = nil } }
            }
        }
        .sheet(item: $editing) { entry in
            NavigationStack {
                Form {
                    TextField("Preset name", text: $alias).autocorrectionDisabled()
                        .textInputAutocapitalization(.never).accessibilityIdentifier("sf2.name")
                    Button("Audition") { Task { await play(entry) } }.disabled(busy)
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                .navigationTitle("Name preset")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { store(entry) }.disabled(alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                            .accessibilityIdentifier("sf2.save")
                    }
                }
            }.interactiveDismissDisabled(busy)
        }
        .onDisappear { audio?.stop(); audio = nil }
        #if DEBUG
        .task { await importSoundFontSmokeFixture() }
        #endif
    }

    #if DEBUG
    @MainActor private func importSoundFontSmokeFixture() async {
        guard let raw = ProcessInfo.processInfo.environment["VGM_STUDIO_SF2_UI_FIXTURE"],
              raw.count <= 50_000, let data = Data(base64Encoded: raw) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Simulator SoundFont.sf2")
            try data.write(to: url)
            await add(url)
        } catch { problem = error.localizedDescription }
    }
    #endif

    private func beginName(_ entry: SavedSoundFontPreset) {
        problem = nil
        alias = entry.name
        editing = entry
    }

    private func store(_ entry: SavedSoundFontPreset) {
        var named = entry
        named.name = String(alias.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        guard named.valid else { return }
        var entries = saved
        if let index = entries.firstIndex(where: { $0.id == named.id }) { entries[index] = named }
        else if entries.count < 128 { entries.append(named) }
        else { problem = "The 128-preset library is full."; return }
        do { presetData = try JSONEncoder().encode(entries); editing = nil }
        catch { problem = error.localizedDescription }
    }

    @MainActor private func add(_ url: URL) async {
        guard !busy, banks.count < 8 else { return }
        busy = true; problem = nil
        defer { busy = false }
        do {
            let imported = try await Task.detached(priority: .userInitiated) { try ImportedSoundFont.importFile(url) }.value
            bankData = try JSONEncoder().encode(banks + [imported])
            bank = imported
        } catch { problem = error.localizedDescription }
    }

    @MainActor private func play(_ entry: SavedSoundFontPreset) async {
        guard !busy else { return }
        busy = true; problem = nil
        defer { busy = false }
        audio?.stop()
        do {
            let pcm = try await Task.detached(priority: .userInitiated) {
                try SoundFontSampler.render(bankURL: ImportedSoundFont.file(entry.bankID), preset: entry.preset,
                                            note: 60, gate: SoundFontSampler.sampleRate / 2)
            }.value
            var wav = Data("RIFF".utf8)
            let bytes = pcm.count * 2
            appendLE(UInt32(bytes + 36), to: &wav)
            wav.append(contentsOf: "WAVEfmt ".utf8)
            appendLE(UInt32(16), to: &wav)
            appendLE(UInt16(1), to: &wav); appendLE(UInt16(2), to: &wav)
            appendLE(UInt32(44_100), to: &wav); appendLE(UInt32(176_400), to: &wav)
            appendLE(UInt16(4), to: &wav); appendLE(UInt16(16), to: &wav)
            wav.append(contentsOf: "data".utf8)
            appendLE(UInt32(bytes), to: &wav)
            pcm.withUnsafeBytes { wav.append(contentsOf: $0) }
            beforePlay()
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let preview = try AVAudioPlayer(data: wav)
            guard preview.play() else { throw PlaybackError(message: "Could not audition this preset") }
            audio = preview
        } catch { problem = error.localizedDescription }
    }
}
