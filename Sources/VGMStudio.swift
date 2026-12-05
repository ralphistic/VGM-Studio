import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import Combine
import UIKit

struct PlaybackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
struct StudioShare: Identifiable {
    let id = UUID()
    let url: URL
}

struct StudioShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@MainActor final class Player: ObservableObject {
    @Published var filename = "No file loaded"
    @Published var voices: [String] = []
    @Published var busy = false
    @Published var playing = false
    @Published var error: String?
    @Published var output: URL?
    @Published var position = 0.0
    @Published private(set) var seeking = false
    private var seekSerial = 0
    @Published var duration = 0.0
    @Published var score: FMScore?
    @Published var editedNotes: [FMNote] = []
    @Published var layout = StudioLayout()
    @Published var spcShifts: [Int:Int] = [:]
    @Published var spcTiming: [Int:SPCTimingEdit] = [:]
    @Published var brrGroups: [StudioBRRAssignment] = []
    @Published var soundFont = SoundFontArrangement()
    @Published var fmGroups: [StudioFMGroup] = []
    @Published var revision = 0
    @Published var editorMessage: String?
    @Published var importStatus = "Ready"
    @Published var editedPreview = false
    private(set) var projectTitle = ""
    @Published private(set) var savedProjectURL: URL?
    var hasTrack: Bool { sourceData != nil }
    private var spcAnalysisCache: SPCAnalysis?
    private var originalDuration = 0.0
    private(set) var spcProfile: SPCPlaybackProfile?

    private var audio: AVAudioPlayer?
    private var sourceData: Data?
    private var live: LiveAudio?
    private var liveNotes: [FMNote]?
    private var editedAudioCache: EditedAudioCache?
    private struct EditedAudioCache {
        let notes: [FMNote]
        let brr: [StudioBRRAssignment]
        let soundFont: SoundFontArrangement
        let mask: Int32
        let file: URL
    }
    @Published var muted: Set<Int> = []
    @Published var soloed: Set<Int> = []
    var hasLive: Bool { live != nil }
    private var muteMask: Int32 { RollMath.mask(count:voices.count,muted:muted,soloed:soloed) }
    private struct ArrangementState: Equatable {
        let notes: [FMNote], layout: StudioLayout
        let muted: Set<Int>, soloed: Set<Int>
        let brr: [StudioBRRAssignment], fm: [StudioFMGroup]
        let pitch: [Int:Int], timing: [Int:SPCTimingEdit], soundFont: SoundFontArrangement
    }
    private var savedState: ArrangementState?
    private var arrangementState: ArrangementState {
        ArrangementState(notes: editedNotes, layout: layout, muted: muted, soloed: soloed, brr: brrGroups,
                         fm: fmGroups, pitch: spcShifts, timing: spcTiming, soundFont: soundFont)
    }
    var hasArrangementEdits: Bool {
        guard let savedState else { return false }
        return arrangementState != savedState
    }
    func mute(_ i:Int) { if muted.contains(i) { muted.remove(i) } else { muted.insert(i) }; live?.setMask(muteMask) }
    func solo(_ i:Int) { soloed = RollMath.exclusiveSolo(soloed,i); live?.setMask(muteMask) }
    func clearMix() { muted=[];soloed=[];live?.setMask(0) }
    func load(_ url: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        importStatus = "Reading selected file…"
        invalidateSeek()
        live?.pause()
        audio?.pause()
        playing = false
        do {
            let imported = try await Task.detached(priority: .userInitiated) { () -> StudioImport.Opened in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let suffix = url.pathExtension
                let fileLimit = StudioImport.limit(for: suffix)
                let isProject = suffix.lowercased() == "vgmstudio"
                let tooLarge = isProject ? "Project exceeds 128 MB" : "File exceeds 64 MB"
                let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
                defer { try? FileManager.default.removeItem(at: local) }
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                    do {
                        if let size = try? readable.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > fileLimit {
                            throw PlaybackError(message: tooLarge)
                        }
                        try FileManager.default.copyItem(at: readable, to: local)
                    } catch { copyError = error }
                }
                if let coordinationError { throw coordinationError }
                if let copyError { throw copyError }
                let size = try local.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= fileLimit else { throw PlaybackError(message: tooLarge) }
                let data = try Data(contentsOf: local, options: .mappedIfSafe)
                return try StudioImport.open(data, fileExtension: suffix, title: url.deletingPathExtension().lastPathComponent)
            }.value
            let parsed = imported.score, source = imported.source
            let restored = imported.project, profile = imported.profile
            let fullLength = profile?.seconds ?? parsed.map { max(1.0 / 44_100, Double($0.duration) / 44_100) }
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            var nextLive: LiveAudio?
            if let fullLength { nextLive = try? LiveAudio(data: source, seconds: fullLength, spc: profile) }
            var fallback: AVAudioPlayer?
            var preview: RenderResult?
            if nextLive == nil {
                preview = try await renderOriginal(imported)
                if let preview {
                    do {
                        let audio = try AVAudioPlayer(contentsOf: preview.url)
                        guard audio.prepareToPlay() else { throw PlaybackError(message: "Audio preparation failed") }
                        fallback = audio
                    } catch {
                        try? FileManager.default.removeItem(at: preview.url)
                        throw error
                    }
                }
            }
            if let output { try? FileManager.default.removeItem(at: output) }
            live?.pause()
            discardEditedAudioCache()
            sourceData = source
            spcProfile = profile
            spcAnalysisCache = nil
            muted = Set(restored?.muted ?? []); soloed = Set(restored?.soloed ?? [])
            layout = restored?.layout ?? StudioLayout()
            spcShifts = restored?.spcPitch ?? [:]; spcTiming = restored?.spcTiming ?? [:]
            brrGroups = restored?.resolvedBRR ?? []; fmGroups = restored?.resolvedFM ?? []
            soundFont = restored?.soundFont ?? SoundFontArrangement()
            score = parsed
            editedNotes = restored?.notes ?? parsed?.notes ?? []
            projectTitle = imported.title
            savedProjectURL = LocalProjects.contains(url) ? url : nil
            revision += 1
            editorMessage = imported.editorError
            editedPreview = false
            audio = fallback
            output = preview?.url
            voices = nextLive?.voices ?? preview?.voices ?? []
            filename = url.lastPathComponent
            originalDuration = fullLength ?? fallback?.duration ?? 0
            duration = nextLive == nil ? (fallback?.duration ?? 0) : originalDuration
            live = nextLive
            liveNotes = nextLive == nil ? nil : parsed?.notes
            live?.setMask(muteMask)
            position = 0
            savedState = arrangementState
            importStatus = restored == nil ? "Loaded" : "Project restored"
        } catch {
            let detail = error.localizedDescription
            self.error = detail == "Wrong file type for this emulator"
                ? "Couldn’t open this file. Choose a supported music file or a VGM Studio project."
                : detail
            importStatus = "Import failed"
        }
    }
    func loadDemo() async {
        guard !busy else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(StudioDemo.title + ".vgm")
            try StudioDemo.make().write(to: url)
            await load(url)
        } catch { self.error = error.localizedDescription }
    }

    private func discardEditedAudioCache() {
        if let file = editedAudioCache?.file {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        editedAudioCache = nil
    }

    private func renderOriginal(_ opened: StudioImport.Opened) async throws -> RenderResult {
        try await Task.detached(priority: .userInitiated) {
            let out = FileManager.default.temporaryDirectory
                .appendingPathComponent("VGM Studio - Original - " + String(UUID().uuidString.prefix(8)) + ".wav")
            return try StudioImport.original(opened, to: out)
        }.value
    }

    func shareOriginal() async -> StudioShare? {
        guard !busy, let sourceData else { return nil }
        let opened = StudioImport.Opened(score: score, editorError: nil, source: sourceData, project: nil,
                                         title: projectTitle, profile: spcProfile)
        if let output { return StudioShare(url: output) }
        busy = true; error = nil; importStatus = "Exporting original audio…"
        defer { busy = false }
        do {
            let render = try await renderOriginal(opened)
            output = render.url
            importStatus = "Ready"
            return StudioShare(url: render.url)
        } catch { self.error = error.localizedDescription; return nil }
    }

    var hasSPC: Bool { spcProfile != nil }
    func inspectSPC() async throws -> SPCAnalysis {
        guard let sourceData, let spcProfile else { throw PlaybackError(message: "Open an SPC file first") }
        if let spcAnalysisCache { return spcAnalysisCache }
        let startedRevision = revision
        let analysis = try await Task.detached(priority: .userInitiated) {
            try SPCAnalysis.analyze(sourceData, seconds: spcProfile.seconds)
        }.value
        if revision == startedRevision { spcAnalysisCache = analysis }
        return analysis
    }
    private func safeFileName(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let name = String(title.components(separatedBy: invalid).joined(separator: "_").prefix(100))
        return name.isEmpty || name == "." || name == ".." ? "VGM Studio" : name
    }

    func saveToProjects() async -> Bool {
        guard !busy else { return false }
        let priorURL = savedProjectURL
        let session = revision, snapshot = arrangementState
        do {
            let staged: StudioShare
            if hasSPC { staged = try await saveSPCProject() }
            else {
                guard let file = await prepareExport(project: true) else { return false }
                staged = file
            }
            defer { try? FileManager.default.removeItem(at: staged.url.deletingLastPathComponent()) }
            guard revision == session, !busy else { return false }
            busy = true; importStatus = "Saving project…"; error = nil
            defer { busy = false }
            let saved = try await Task.detached(priority: .userInitiated) {
                try LocalProjects.save(from: staged.url, replacing: priorURL)
            }.value
            savedProjectURL = saved
            savedState = snapshot
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func saveSPCProject() async throws -> StudioShare {
        guard let sourceData, hasSPC else { throw PlaybackError(message: "Open an SPC file first") }
        let project = StudioProject(title: projectTitle, source: sourceData, notes: [],
                                    muted: muted.sorted(), soloed: soloed.sorted(), spcPitch: spcShifts,
                                    spcTiming: spcTiming, fmGroups: fmGroups,
                                    soundFont: soundFont.groups.isEmpty ? nil : soundFont)
        let fileName = safeFileName(projectTitle)
        let url = try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent(fileName + ".vgmstudio")
            do { try project.encode().write(to: url, options: .atomic); return url }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
        }.value
        return StudioShare(url: url)
    }
    func exportSPCPreview(analysis: SPCAnalysis? = nil) async throws -> StudioShare {
        guard let sourceData, let spcProfile else { throw PlaybackError(message: "Open an SPC file first") }
        let mask = UInt8(truncatingIfNeeded: muteMask), timing = spcTiming, swaps = fmGroups, shifts = spcShifts
        let sf = soundFont
        let url = try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent("SNES - Edited.wav")
            do {
                _ = try SPCStreamingExport.render(sourceData, profile: spcProfile, to: url, analysis: analysis,
                                                  shifts: shifts, timing: timing, muteMask: mask, swaps: swaps, soundFont: sf)
                return url
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }.value
        return StudioShare(url: url)
    }
    private var availableFMIDs: Set<Int> { Set(editedNotes.filter { (0..<6).contains($0.channel) }.map(\.id)) }

    private var activeBRRGroups: [StudioBRRAssignment] {
        let available = availableFMIDs
        return brrGroups.compactMap {
            let ids = $0.ids.intersection(available)
            return ids.isEmpty ? nil : StudioBRRAssignment(ids: ids, instrument: $0.instrument)
        }
    }
    private var activeSoundFont: SoundFontArrangement { soundFont.keeping(availableFMIDs) }

    func applySoundFont(_ entry: SavedSoundFontPreset, selected: Set<Int>,
                        spcIDs: Set<Int>? = nil, root: Int? = nil) async throws {
        let snes = spcIDs != nil
        let available = spcIDs ?? availableFMIDs
        var chosen = selected.intersection(available)
        let timed = Set(spcTiming.keys)
        if snes { chosen.subtract(timed) }
        guard !busy, !chosen.isEmpty, snes == hasSPC, snes == (root != nil) else {
            throw PlaybackError(message: snes ? "Select SNES notes without timing edits" : "Select Genesis FM notes first")
        }
        busy = true; importStatus = "Loading SoundFont preset…"
        defer { busy = false }
        let current = soundFont.keeping(available)
        let bank: EmbeddedSoundFontBank
        if let stored = current.banks.first(where: { $0.id == entry.bankID }) { bank = stored }
        else {
            bank = try await Task.detached(priority: .userInitiated) {
                let file = try ImportedSoundFont.file(entry.bankID)
                let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
                return EmbeddedSoundFontBank(id: entry.bankID, bytes: bytes)
            }.value
        }
        let updated = current.applying(entry, ids: chosen, bank: bank, root: root)
        let retainedBRR = StudioBRRAssignment.removing(chosen, from: activeBRRGroups)
        let retainedFM = StudioFMGroup.removing(chosen, from: fmGroups)
        var excluded = retainedBRR.reduce(into: Set<Int>()) { $0.formUnion($1.ids) }
        if snes {
            excluded.formUnion(timed)
            for group in retainedFM { excluded.formUnion(group.ids) }
        }
        guard updated.validated(available: available, excluding: excluded) else {
            throw PlaybackError(message: "Use up to 48 SoundFont notes, 16 presets, and 48 MB of banks per project")
        }
        stop()
        soundFont = updated
        if snes { fmGroups = retainedFM } else { brrGroups = retainedBRR }
    }

    func applyBRRGroups(_ groups: [StudioBRRAssignment]) {
        let replaced = groups.reduce(into: Set<Int>()) { $0.formUnion($1.ids) }
        soundFont = activeSoundFont.keeping(availableFMIDs.subtracting(replaced))
        brrGroups = groups
    }

    func proposedBRRGroups(instrument: BRRInstrument, selected: Set<Int>) throws -> [StudioBRRAssignment] {
        let available = availableFMIDs
        let chosen = selected.intersection(available)
        guard !chosen.isEmpty else { throw PlaybackError(message: "Select Genesis FM notes first") }
        let groups = StudioBRRAssignment.applying(.init(ids: chosen, instrument: instrument), to: activeBRRGroups)
        guard StudioBRRAssignment.checkedIDs(groups, available: available) != nil
        else { throw PlaybackError(message: "Use up to 32 swap groups and 512 swapped Genesis notes") }
        return groups
    }
    func exportBRRReplacement(groups: [StudioBRRAssignment], includeSoundFontOnly: Bool = false) async throws -> StudioShare {
        guard let sourceData, let score else { throw PlaybackError(message: "Open a Genesis arrangement first") }
        let notes = editedNotes, mask = muteMask, available = availableFMIDs
        guard let chosen = StudioBRRAssignment.checkedIDs(groups, available: available) else {
            throw PlaybackError(message: "Select Genesis FM notes first")
        }
        let sf = activeSoundFont.keeping(available.subtracting(chosen))
        guard !chosen.isEmpty || (includeSoundFontOnly && !sf.groups.isEmpty) else {
            throw PlaybackError(message: "Select Genesis FM notes first")
        }
        let url = try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let out = folder.appendingPathComponent("Genesis - Instrument Preview.wav")
            do {
                try GenesisInstrumentMix.render(source: sourceData, score: score, notes: notes, muteMask: mask,
                                                brr: groups, soundFont: sf, to: out)
                return out
            } catch { try? FileManager.default.removeItem(at: folder); throw error }
        }.value
        return StudioShare(url: url)
    }
    func prepareExport(project: Bool) async -> StudioShare? {
        guard !busy, let sourceData, let score else { return nil }
        let notes = editedNotes, title = projectTitle, mask = muteMask
        let name = safeFileName(title)
        let settings = layout, muted = self.muted.sorted(), soloed = self.soloed.sorted()
        let groups = activeBRRGroups, sf = activeSoundFont
        busy = true; error = nil
        importStatus = project ? "Saving project…" : "Rendering edited WAV…"
        defer { busy = false }
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                do {
                    if project {
                        let out = folder.appendingPathComponent(name + ".vgmstudio")
                        try StudioProject(title: title, source: sourceData, notes: notes, layout: settings, muted: muted, soloed: soloed, brrGroups: groups,
                                          soundFont: sf.groups.isEmpty ? nil : sf).encode().write(to: out, options: .atomic)
                        return out
                    }
                    let out = folder.appendingPathComponent(name + " - Edited.wav")
                    try GenesisInstrumentMix.render(source: sourceData, score: score, notes: notes, muteMask: mask,
                                                    brr: groups, soundFont: sf, to: out)
                    return out
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
            }.value
            return StudioShare(url: url)
        } catch { self.error = error.localizedDescription; return nil }
    }
    func audition(channel: Int, notes: [FMNote], from time: Double = 0) async {
        await playArrangement(from:time)
    }
    func playArrangement(from time:Double? = nil) async {
        guard !busy, let sourceData else { return }
        let target=time ?? position
        let groups = activeBRRGroups, sf = activeSoundFont
        if !groups.isEmpty || !sf.groups.isEmpty {
            live?.pause(); audio?.pause()
            busy = true; error = nil; importStatus = "Preparing instrument swap…"
            defer { busy = false }
            do {
                let renderedURL: URL
                if let cache = editedAudioCache, cache.notes == editedNotes, cache.brr == groups,
                   cache.soundFont == sf, cache.mask == muteMask, FileManager.default.fileExists(atPath: cache.file.path) {
                    renderedURL = cache.file
                } else {
                    let notes = editedNotes, mask = muteMask
                    let rendered = try await exportBRRReplacement(groups: groups, includeSoundFontOnly: true)
                    discardEditedAudioCache()
                    renderedURL = rendered.url
                    editedAudioCache = EditedAudioCache(notes: notes, brr: groups, soundFont: sf, mask: mask, file: renderedURL)
                }
                let next = try AVAudioPlayer(contentsOf: renderedURL)
                next.currentTime = min(next.duration, max(0,target))
                guard next.prepareToPlay(), next.play() else { throw PlaybackError(message: "Unable to play the instrument swap") }
                invalidateSeek(); live = nil; liveNotes = nil
                audio = next; duration = next.duration; editedPreview = true; sync()
            } catch { self.error = error.localizedDescription; sync() }
            return
        }
        if let live, liveNotes == editedNotes {
            do {
                if let time { try live.seek(time) }
                if live.playing {live.pause()} else {try live.play()}
                sync()
            } catch {self.error=error.localizedDescription}
            return
        }
        invalidateSeek();busy=true;error=nil;importStatus="Preparing arrangement…";live?.pause();audio?.pause();sync()
        defer{busy=false}
        let notes=editedNotes, parsed=score
        let seconds=parsed.map { Double(StudioTimeline.editedLength(original: $0.duration, notes: notes)) / 44100 } ?? originalDuration
        do {
            let data=try await Task.detached(priority:.userInitiated) {
                if let parsed {return try parsed.arrangement(source:sourceData,edited:notes)}
                return sourceData
            }.value
            let next=try LiveAudio(data:data,seconds:seconds)
            next.setMask(muteMask)
            try next.seek(target);try next.play()
            live=next;liveNotes=notes;duration=seconds;editedPreview=parsed?.notes != notes
            sync()
        } catch {self.error=error.localizedDescription}
    }
    func restoreOriginal() {
        guard !busy,let sourceData else{return}
        invalidateSeek();live?.pause(); audio?.pause()
        do {
            let next=try LiveAudio(data:sourceData,seconds:originalDuration,spc:spcProfile)
            next.setMask(muteMask);try next.seek(position)
            live=next;liveNotes=score?.notes ?? [];duration=originalDuration;editedPreview=false;sync()
        } catch {self.error=error.localizedDescription}
    }
    func toggle() {
        if let live {
            do { if live.playing {live.pause()} else {try live.play()} }
            catch {self.error=error.localizedDescription}
            sync();return
        }
        guard let audio else{return}
        if audio.isPlaying {audio.pause()} else {
            if audio.currentTime>=audio.duration {audio.currentTime=0}
            if !audio.play(){error="Playback failed"}
        }
        sync()
    }
    func stop() {
        invalidateSeek()
        if let live {live.pause();try? live.seek(0)} else {audio?.stop();audio?.currentTime=0}
        sync()
    }
    private func invalidateSeek() {
        seekSerial += 1; seeking=false; live?.cancelSeek()
    }
    func seek(_ time:Double) {
        let target=min(duration,max(0,time))
        if let live {
            seekSerial+=1;let token=seekSerial
            seeking=true;position=target
            live.seekAsync(target) { [weak self,weak live] success,message in
                guard let self, let live, self.live === live,self.seekSerial==token else{return}
                self.seeking=false
                if !success {self.error=message ?? "Seek failed"}
                self.sync()
            }
        } else {audio?.currentTime=target;sync()}
    }
    func sync() {
        if let live {
            let state=live.playing
            if playing != state {playing=state}
            if !seeking {let p=live.position;if abs(p-position)>0.001 {position=p}}
        } else {
            let state=audio?.isPlaying ?? false
            if playing != state {playing=state}
            let p=audio?.currentTime ?? 0
            if abs(p-position)>0.001 {position=p}
        }
    }

}
@main struct VGMStudioApp: App {
    var body: some Scene { WindowGroup { StudioView() } }
}
struct StudioView: View {
    @StateObject private var player = Player()
    @State private var importing = false
    @State private var pickerStatus: String?
    private enum NextOpen { case picker, file(URL) }
    @State private var pendingOpen: NextOpen?
    @State private var confirmForwarded = false
    @State private var showMixer = false
    @State private var showProjects = false
    @State private var showPrivacy = false
    @State private var projectURL: URL?
    @State private var share: StudioShare?
    @State private var scrub: Double?

    private func requestOpen(_ destination: NextOpen) {
        if player.hasArrangementEdits {
            pendingOpen = destination
            confirmForwarded = true
        } else { proceedToOpen(destination) }
    }

    private func proceedToOpen(_ destination: NextOpen) {
        switch destination {
        case .picker: importing = true
        case .file(let url): openMusic(url)
        }
    }

    private func openMusic(_ url: URL) {
        guard !player.busy else { pickerStatus = "Wait for the current file to finish loading, then open this file again."; return }
        pickerStatus = nil
        Task { await player.load(url) }
    }

    #if DEBUG
    private static func preparePickerFixture() -> URL? {
        guard ProcessInfo.processInfo.environment["VGM_STUDIO_UI_FILES"] == "1" else { return nil }
        do {
            let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let dir = docs.appendingPathComponent("VGM Studio Test Files", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let good = dir.appendingPathComponent("Playable Track.vgm")
            let bad = dir.appendingPathComponent("Damaged Track.vgm")
            if !FileManager.default.fileExists(atPath: good.path) {
                try StudioDemo.make().write(to: good, options: .atomic)
            }
            if !FileManager.default.fileExists(atPath: bad.path) {
                try Data([0x76, 0x67, 0x6D]).write(to: bad, options: .atomic)
            }
            return dir
        } catch { return nil }
    }
    private func runImportSmokeIfRequested() async {
        guard let encoded = ProcessInfo.processInfo.environment["VGM_STUDIO_UI_FIXTURE"],
              encoded.count <= 160_000, let data = Data(base64Encoded: encoded) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            let ext = ProcessInfo.processInfo.environment["VGM_STUDIO_UI_FIXTURE_KIND"] == "spc" ? "spc" : "vgz"
            let url = dir.appendingPathComponent("Simulator Smoke." + ext)
            try data.write(to:url)
            await player.load(url)
        } catch { pickerStatus = error.localizedDescription }
    }
    #endif
    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if player.hasTrack {
                        transport
                        workspaceActions
                    } else {
                        welcome
                    }
                    Button { showProjects = true } label: {
                        StudioActionRow(symbol: "folder", title: "Projects", detail: "Reopen your saved arrangements")
                    }.buttonStyle(.plain).accessibilityLabel("Projects").disabled(player.busy)
                    NavigationLink {
                        SoundFontLibraryView(beforePlay: { player.stop() })
                    } label: {
                        StudioActionRow(symbol: "pianokeys", title: "SoundFont library",
                                        detail: "Import, audition and organise your sounds")
                    }
                    .buttonStyle(.plain).accessibilityLabel("SoundFont library").disabled(player.busy)
                    Button("Privacy") { showPrivacy = true }
                        .font(.footnote).padding(.horizontal, 4)
                    if player.busy {
                        ProgressView(player.importStatus)
                            .font(.footnote).padding(.horizontal, 4)
                    }
                    if let error = player.error ?? pickerStatus {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.red).padding(.horizontal, 4)
                            .accessibilityIdentifier("studio.importError")
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .tint(StudioTheme.accent)
            .navigationTitle("VGM Studio")
            .toolbar {
                if player.hasTrack {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { requestOpen(.picker) } label: { Image(systemName:"folder") }
                            .accessibilityLabel("Open music or project").disabled(player.busy)
                    }
                }
            }
        }.tint(StudioTheme.accent).sheet(isPresented: $importing) {
            MusicDocumentPicker(startDirectory: {
                #if DEBUG
                return Self.preparePickerFixture()
                #else
                return nil
                #endif
            }()) { result in
                // UIKit can dismiss its presented picker before calling the delegate.
                // Start the import from the callback, not from SwiftUI's onDismiss.
                importing = false
                switch result {
                case .success(let url): openMusic(url)
                case .failure(let error):
                    if error.localizedDescription != "Selection cancelled" { pickerStatus = error.localizedDescription }
                }
            }
        }.onReceive(timer) { _ in
            if player.playing || player.seeking { player.sync() }
        }
        .sheet(isPresented: $showProjects, onDismiss: {
            if let projectURL { self.projectURL = nil; requestOpen(.file(projectURL)) }
        }) {
            StudioProjectsView { projectURL = $0 }
        }
        .sheet(isPresented: $showPrivacy) {
            NavigationStack {
                List {
                    Section("Music stays on your device") {
                        Text("VGM Studio processes music on this device. It doesn’t require an account, collect usage data, or send your files to the developer.")
                    }
                    Section("Saving and sharing") {
                        Text("You choose which files to open and where to share exports. Projects you save in the app can be managed from Projects. Your file provider and device backup settings may keep their own copies.")
                    }
                }
                .navigationTitle("Privacy")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showPrivacy = false } } }
            }.tint(StudioTheme.accent)
        }
        .sheet(isPresented: $showMixer) { StudioMixer(player: player) }
        .sheet(item: $share) { item in StudioShareSheet(url: item.url) }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            requestOpen(.file(url))
        }
        .confirmationDialog("Save your changes?", isPresented: $confirmForwarded, titleVisibility: .visible) {
            if player.score != nil || player.hasSPC {
                Button("Save and continue") {
                    if let pendingOpen {
                        self.pendingOpen = nil
                        Task {
                            if await player.saveToProjects() { proceedToOpen(pendingOpen) }
                        }
                    }
                }
            }
            Button("Continue without saving", role: .destructive) {
                if let pendingOpen { proceedToOpen(pendingOpen) }
                pendingOpen = nil
            }
            Button("Cancel", role: .cancel) { pendingOpen = nil }
        } message: {
            Text("Save this arrangement to Projects before opening something else.")
        }
        #if DEBUG
        .task { _ = Self.preparePickerFixture(); await runImportSmokeIfRequested() }
        .preferredColorScheme(ProcessInfo.processInfo.environment["VGM_STUDIO_UI_DARK"] == "1" ? .dark : nil)
        .dynamicTypeSize(ProcessInfo.processInfo.environment["VGM_STUDIO_UI_LARGE"] == "1"
                         ? DynamicTypeSize.accessibility2...DynamicTypeSize.accessibility5
                         : DynamicTypeSize.xSmall...DynamicTypeSize.accessibility5)
        #endif
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "waveform")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(StudioTheme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text("Start a session").font(.title2.bold())
                Text("Open a soundtrack to play, edit its notes, or try a different instrument.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Button { requestOpen(.picker) } label: {
                Label("Open music or project", systemImage: "folder")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent).tint(StudioTheme.primaryButton).disabled(player.busy)
            Button { Task { await player.loadDemo() } } label: {
                Label("Try the demo", systemImage: "music.note")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.bordered).disabled(player.busy)
            Text("Genesis VGM / VGZ  ·  SNES SPC").font(.caption).foregroundStyle(.secondary)
        }
        .studioCard()
    }

    private var transport: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(player.hasSPC ? "SUPER NINTENDO" : player.score != nil ? "SEGA GENESIS" : "MUSIC FILE")
                .font(.caption2.weight(.semibold)).tracking(1.4).foregroundStyle(.secondary)
            Text(player.projectTitle.isEmpty ? player.filename : player.projectTitle)
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Slider(value: Binding(get: { scrub ?? player.position }, set: { value in
                if scrub != nil { scrub = value } else { player.seek(value) }
            }), in: 0...max(player.duration, 0.01), onEditingChanged: { editing in
                if editing { scrub = player.position }
                else if let target = scrub { scrub = nil; player.seek(target) }
            }).accessibilityLabel("Playback position").disabled(player.busy)
            HStack {
                Text(StudioTheme.time(scrub ?? player.position))
                Spacer()
                Text(StudioTheme.time(player.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Button { player.toggle() } label: {
                    Label(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                        .contentTransition(.identity).animation(nil, value: player.playing)
                }.buttonStyle(.borderedProminent).tint(StudioTheme.primaryButton)
                Button { scrub = nil; player.stop() } label: {
                    Image(systemName: "stop.fill").frame(width: 36, height: 32)
                }.buttonStyle(.bordered).accessibilityLabel("Stop")
                Menu {
                    Button("Export original WAV", systemImage: "square.and.arrow.up") {
                        Task { share = await player.shareOriginal() }
                    }
                    if player.editedPreview {
                        Button("Restore original playback", systemImage: "arrow.counterclockwise") { player.restoreOriginal() }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel("Playback options")
            }.disabled(player.busy)
            if player.spcProfile?.isCapped == true {
                Text("SPC playback is limited to five minutes.").font(.caption).foregroundStyle(.secondary)
            }
        }.studioCard()
    }

    private var workspaceActions: some View {
        VStack(spacing: 10) {
            if let score = player.score {
                NavigationLink {
                    PianoRoll(player: player, score: score).id(player.revision)
                } label: {
                    StudioActionRow(symbol: "rectangle.split.3x1", title: "Arrangement",
                                    detail: "Edit notes and swap instruments")
                }.accessibilityLabel("Open arrangement & piano roll")
            } else if player.hasSPC {
                NavigationLink {
                    SPCInspection(player: player).id(player.revision)
                } label: {
                    StudioActionRow(symbol: "rectangle.split.3x1", title: "Arrangement",
                                    detail: "Edit SNES notes and instruments")
                }.accessibilityLabel("Open SNES arrangement")
            } else if let message = player.editorMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if !player.voices.isEmpty {
                Button { showMixer = true } label: {
                    StudioActionRow(symbol: "slider.horizontal.3", title: "Mixer",
                                    detail: "\(player.voices.count) channels")
                }
            }
        }.buttonStyle(.plain).disabled(player.busy)
    }

}

struct MusicDocumentPicker: UIViewControllerRepresentable {
    var startDirectory: URL? = nil
    let completion: (Result<URL, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        if let startDirectory { picker.directoryURL = startDirectory }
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
