import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import Combine
import UIKit

struct PlaybackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
private func check(_ error: UnsafePointer<CChar>?) throws {
    if let error { throw PlaybackError(message: String(cString: error)) }
}
struct RenderResult: Sendable {
    let url: URL
    let voices: [String]
    let seconds: Double
}
private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}
func render(_ url: URL) throws -> RenderResult {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= 64 * 1024 * 1024 else { throw PlaybackError(message: "File exceeds 64 MB import limit") }
    let data = try Data(contentsOf: url)
    guard !data.isEmpty, data.count <= 64 * 1024 * 1024 else { throw PlaybackError(message: "Empty or oversized music file") }
    let rate: Int32 = 44100
    var emu: OpaquePointer?
    try data.withUnsafeBytes { bytes in
        try check(gme_open_data(bytes.baseAddress, bytes.count, &emu, rate))
    }
    guard let emu else { throw PlaybackError(message: "Unable to open music file") }
    defer { gme_delete(emu) }
    gme_ignore_silence(emu, 1) // Preserve source timeline for note editing.
    try check(gme_start_track(emu, 0))
    let voices = (0..<gme_voice_count(emu)).map { index in
        gme_voice_name(emu, index).map { String(cString: $0) } ?? "Channel \(index + 1)"
    }
    var pcm = Data()
    let maxFrames = Int(rate) * 60
    pcm.reserveCapacity(maxFrames * 4)
    var samples = [Int16](repeating: 0, count: 8192)
    var frames = 0
    while frames < maxFrames && gme_track_ended(emu) == 0 {
        try Task.checkCancellation()
        let count = min(4096, maxFrames - frames)
        try samples.withUnsafeMutableBufferPointer { buf in
            try check(gme_play(emu, Int32(count * 2), buf.baseAddress))
        }
        samples.withUnsafeBytes { pcm.append(contentsOf: $0.prefix(count * 4)) }
        frames += count
    }
    guard frames > 0 else { throw PlaybackError(message: "No audio decoded") }
    var wav = Data("RIFF".utf8)
    appendLE(UInt32(36 + pcm.count), to: &wav)
    wav.append(contentsOf: "WAVEfmt ".utf8)
    appendLE(UInt32(16), to: &wav)
    appendLE(UInt16(1), to: &wav)
    appendLE(UInt16(2), to: &wav)
    appendLE(UInt32(rate), to: &wav)
    appendLE(UInt32(rate * 4), to: &wav)
    appendLE(UInt16(4), to: &wav)
    appendLE(UInt16(16), to: &wav)
    wav.append(contentsOf: "data".utf8)
    appendLE(UInt32(pcm.count), to: &wav)
    wav.append(pcm)
    let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
    try wav.write(to: out, options: .atomic)
    return RenderResult(url: out, voices: voices, seconds: Double(frames) / Double(rate))
}
@MainActor final class Player: ObservableObject {
    @Published var filename = "No file loaded"
    @Published var voices: [String] = []
    @Published var busy = false
    @Published var playing = false
    @Published var error: String?
    @Published var output: URL?
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published var score: FMScore?
    @Published var editedNotes: [FMNote] = []
    @Published var revision = 0
    @Published var editorMessage: String?
    @Published var importStatus = "Ready"
    @Published var editedPreview = false
    private var originalOutput: URL?

    private var audio: AVAudioPlayer?
    func load(_ url: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        importStatus = "Reading selected file…"
        audio?.pause()
        playing = false
        do {
            let (result, parsed, editorError) = try await Task.detached(priority: .userInitiated) { () -> (RenderResult, FMScore?, String?) in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
                defer { try? FileManager.default.removeItem(at: local) }
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                    do { try FileManager.default.copyItem(at: readable, to: local) } catch { copyError = error }
                }
                if let coordinationError { throw coordinationError }
                if let copyError { throw copyError }
                let result = try render(local)
                do { return (result, try FMScore.parse(Data(contentsOf: local)), nil) }
                catch { return (result, nil, error.localizedDescription) }
            }.value
            do {
                let next = try AVAudioPlayer(contentsOf: result.url)
                try AVAudioSession.sharedInstance().setCategory(.playback)
                try AVAudioSession.sharedInstance().setActive(true)
                guard next.prepareToPlay() else { throw PlaybackError(message: "Audio preparation failed") }
                if let output { try? FileManager.default.removeItem(at: output) }
                if let originalOutput, originalOutput != output { try? FileManager.default.removeItem(at: originalOutput) }
                originalOutput = result.url
                score = parsed
                editedNotes = parsed?.notes ?? []
                revision += 1
                editorMessage = editorError
                editedPreview = false
                audio = next
                output = result.url
                voices = result.voices
                filename = url.lastPathComponent
                duration = next.duration
                position = 0
                importStatus = "Loaded"
            } catch {
                try? FileManager.default.removeItem(at: result.url)
                throw error
            }
        } catch { self.error = error.localizedDescription; importStatus = "Import failed" }
    }
    func audition(channel: Int, notes: [FMNote], from time: Double = 0) async {
        guard !busy, let score else { return }
        busy = true; error = nil; audio?.pause(); sync()
        defer { busy = false }
        do {
            let data = try score.audition(channel: channel, edited: notes)
            let result = try await Task.detached(priority: .userInitiated) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".vgm")
                defer { try? FileManager.default.removeItem(at: url) }
                try data.write(to: url)
                return try render(url)
            }.value
            do {
                let next = try AVAudioPlayer(contentsOf: result.url)
                guard next.prepareToPlay() else { throw PlaybackError(message:"Edited audio preparation failed") }
                if let output, output != originalOutput { try? FileManager.default.removeItem(at: output) }
                audio = next; output = result.url; editedPreview = true
                duration = next.duration; next.currentTime = min(max(0,time),max(0,next.duration-0.01)); position = next.currentTime
                if !next.play() { error = "Edited playback failed" }
                sync()
            } catch { try? FileManager.default.removeItem(at: result.url); throw error }
        } catch { self.error = error.localizedDescription }
    }
    func restoreOriginal() {
        guard !busy, let originalOutput else { return }
        do {
            let next = try AVAudioPlayer(contentsOf: originalOutput)
            guard next.prepareToPlay() else { throw PlaybackError(message:"Original audio preparation failed") }
            audio?.stop()
            if let output, output != originalOutput { try? FileManager.default.removeItem(at: output) }
            audio = next; output = originalOutput; editedPreview = false
            duration = next.duration; sync()
        } catch { self.error = error.localizedDescription }
    }
    func toggle() {
        guard let audio else { return }
        if audio.isPlaying { audio.pause() }
        else {
            if audio.currentTime >= audio.duration { audio.currentTime = 0 }
            if !audio.play() { error = "Playback failed" }
        }
        sync()
    }
    func stop() { audio?.stop(); audio?.currentTime = 0; sync() }
    func seek(_ time: Double) { audio?.currentTime = time; sync() }
    func sync() {
        playing = audio?.isPlaying ?? false
        position = audio?.currentTime ?? 0
    }
}
@main struct VGMStudioApp: App {
    var body: some Scene { WindowGroup { StudioView() } }
}
struct StudioView: View {
    @StateObject private var player = Player()
    @State private var importing = false
    @State private var pickerStatus = "Choose a music file"
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationStack {
            List {
                Section("Source") {
                    Button { importing = true } label: { Label("Open VGM / VGZ / SPC", systemImage: "folder") }.disabled(player.busy)
                    Text(player.filename).font(.subheadline)
                    Text(player.busy ? player.importStatus : pickerStatus).font(.caption).foregroundStyle(.secondary)
                    if player.busy { ProgressView("Decoding preview…") }
                    if let error = player.error { Text(error).foregroundStyle(.red) }
                }
                Section(player.editedPreview ? "Edited solo preview · up to 60 seconds" : "Original playback · up to 60 seconds") {
                    HStack {
                        Button { player.toggle() } label: { Label(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill") }
                        Spacer()
                        Button { player.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    }.buttonStyle(.borderless).disabled(player.output == nil || player.busy)
                    if player.duration > 0 {
                        Slider(value: Binding(get: { player.position }, set: { player.seek($0) }), in: 0...player.duration).disabled(player.busy)
                        Text(String(format: "%.1f / %.1f s", player.position, player.duration)).font(.caption).monospacedDigit()
                    }
                    if let url = player.output { ShareLink(item: url) { Label("Export preview WAV", systemImage: "square.and.arrow.up") }.disabled(player.busy) }
                }
                Section("Note editor") {
                    if let score = player.score {
                        NavigationLink("Open FM piano roll") { PianoRoll(player: player, score: score).id(player.revision) }.disabled(player.busy)
                    } else if let message = player.editorMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
                    if player.editedPreview { Button("Restore original playback") { player.restoreOriginal() }.disabled(player.busy) }
                }
                Section("Emulator channels") {
                    ForEach(Array(player.voices.enumerated()), id: \.offset) { index, name in Text("\(index + 1). \(name)") }
                }
            }.navigationTitle("VGM Studio")
        }.sheet(isPresented: $importing) {
            MusicDocumentPicker { result in
                importing = false
                switch result {
                case .success(let url):
                    pickerStatus = "Selected: " + url.lastPathComponent
                    Task { await player.load(url) }
                case .failure(let error):
                    pickerStatus = error.localizedDescription
                }
            }
        }.onReceive(timer) { _ in player.sync() }
    }
}

struct MusicDocumentPicker: UIViewControllerRepresentable {
    let completion: (Result<URL, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Result<URL, Error>) -> Void
        init(completion: @escaping (Result<URL, Error>) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { completion(.failure(PlaybackError(message: "No file returned by picker"))); return }
            completion(.success(url))
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            completion(.failure(PlaybackError(message: "Selection cancelled")))
        }
    }
}
