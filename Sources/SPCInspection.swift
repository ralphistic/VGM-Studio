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
    @State private var browseNotes = false
    @State private var dragPreview: SPCRollGrid.Edit?
    @State private var pitchFocus: Int?
    private var timing: [Int:SPCTimingEdit] { player.spcTiming }
    private var hasEdits: Bool { !shifts.isEmpty || !timing.isEmpty || !player.fmGroups.isEmpty || !player.soundFont.groups.isEmpty }
    private var fmIDs: Set<Int> { player.fmGroups.reduce(into: Set<Int>()) { $0.formUnion($1.ids) } }
    private var swapIDs: Set<Int> { fmIDs.union(player.soundFont.ids) }
    @State private var soundFontSelection: SoundFontSelection?
    private struct SoundFontSelection: Identifiable {
        let id = UUID()
        let chosen: Set<Int>
        let available: Set<Int>
        let root: Int
    }
    @State private var showSoundTools = false
    @State private var scope = SwapScope.note
    @State private var phraseStart: Int?
    @State private var swapRoot = 60
    private var shifts: [Int:Int] { player.spcShifts }
    @State private var editedAudio: AVAudioPlayer?
    @State private var export: StudioShare?
    @State private var rendering = false
    @State private var savedHere = false
    @AppStorage("vgm.brr.library.v1") private var savedBRR = Data()
    @AppStorage("vgm.fm.library.v1") private var savedFM = Data()
    @State private var sampleSaved: String?
    @State private var editBRR: BRRInstrument?
    @State private var showSamples = false
    @State private var sampleShare: StudioShare?

    private func draft(_ sample: SPCSample) -> BRRInstrument {
        BRRInstrument(name: "\(player.filename) · Sample \(sample.id)", brr: sample.brr, loopByteOffset: sample.loopByteOffset)
    }

    private func save(_ instrument: BRRInstrument) throws {
        guard instrument.valid else { throw PlaybackError(message: "This sample cannot fit in the replacement synth") }
        var library = BRRInstrument.library(savedBRR)
        if let index = library.firstIndex(where: { $0.id == instrument.id }) {
            library[index] = instrument
        } else if library.count < 40 {
            library.append(instrument)
        } else { throw PlaybackError(message: "The BRR library is full") }
        savedBRR = try JSONEncoder().encode(library)
        sampleSaved = "Saved \(instrument.name) to the instrument library"
    }

    private func transpose(_ delta: Int) {
        guard let selected else { return }
        let shift = min(24, max(-24, (shifts[selected.id] ?? 0) + delta))
        guard delta != 0 else { return }
        if shift == 0 { player.spcShifts.removeValue(forKey: selected.id) }
        else { player.spcShifts[selected.id] = shift }
        editedAudio?.stop()
        export = nil
    }

    private func retime(_ note: SPCVoiceNote, move: Int = 0, resize: Int = 0) {
        guard let result, !swapIDs.contains(note.id) else { return }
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
            .font(.caption.monospacedDigit()).accessibilityIdentifier("spc.timing")
        if swapIDs.contains(note.id) {
            Text("Clear this note’s instrument swap to edit its timing.").font(.caption).foregroundStyle(.secondary)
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
            } else if issue == nil {
                ProgressView("Preparing the arrangement…")
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }
        .navigationTitle("SNES arrangement")
        .navigationBarTitleDisplayMode(.inline)
        .tint(StudioTheme.accent)
        .sheet(isPresented: $browseNotes) {
            if let result {
                let track = result.notes.filter { $0.voice == selectedVoice }
                StudioNoteBrowser(count: track.count, rowAt: { index in
                    let note = track[index]
                    let time = Double(noteSpan(note, frames: Int(result.seconds * 32_000)).lowerBound) / 32_000
                    let shift = shifts[note.id] ?? 0
                    return StudioNoteBrowser.Row(id: note.id, title: String(format: "Note at %.2f seconds", time),
                                                detail: String(format: "Sample %d · Pitch %+d st", note.source, shift))
                }) { id in selected = track.first { $0.id == id } }
            }
        }
        .sheet(item: $share) { item in StudioShareSheet(url: item.url) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Instruments", systemImage: "waveform") { showSamples = true }
                    .disabled(result == nil)
                    .accessibilityHint("Open samples from this song and saved SNES instruments")
            }
        }
        .sheet(isPresented: $showSamples) {
            NavigationStack {
                if let result {
                    List {
                        sampleSection(result)
                        brrLibrarySection
                    }
                    .navigationTitle("SNES instruments")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showSamples = false }
                        }
                    }
                    .sheet(item: $editBRR) { entry in
                        BRRInstrumentEditor(instrument: entry, beforePreview: {
                            player.stop(); editedAudio?.stop()
                        }, onSave: save)
                    }
                    .sheet(item: $sampleShare) { StudioShareSheet(url: $0.url) }
                }
            }.tint(StudioTheme.accent)
        }
        .sheet(isPresented: $showSoundTools) {
            NavigationStack {
                if let result {
                    List { Section("Replace the instrument") { fmSwapControls(result) } }
                        .navigationTitle("Change sound")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showSoundTools = false }
                            }
                        }
                        .sheet(item: $soundFontSelection) { selection in
                            SoundFontSwapView(player: player, ids: selection.chosen,
                                              spcIDs: selection.available, root: selection.root,
                                              onApplied: { invalidateSwaps() })
                        }
                }
            }.tint(StudioTheme.accent)
        }
        .alert("Project saved", isPresented: $savedHere) {
            Button("OK", role: .cancel) {}
        } message: { Text("Open it anytime from Projects.") }
        .onDisappear { editedAudio?.stop() }
        .onChange(of: selectedVoice) { _, _ in selected = nil; phraseStart = nil; pitchFocus = nil; dragPreview = nil }
        .task {
            guard result == nil, issue == nil else { return }
            do { result = try await player.inspectSPC() }
            catch { issue = error.localizedDescription }
        }
    }

    private func traceSection(_ result: SPCAnalysis) -> some View {
        Section("Tracks & notes") {
            if result.truncated { Text("This track has more notes than can be shown.").font(.caption).foregroundStyle(.secondary) }
            Picker("Track", selection: $selectedVoice) {
                ForEach(0..<8) { index in Text("Track \(index + 1)").tag(index) }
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
            if notes.isEmpty { Text("No notes start on this track") }
            else {
                voiceRoll(notes, seconds: result.seconds)
                Button("Browse notes", systemImage: "list.bullet") { browseNotes = true }
            }
            if selected == nil {
                Text("Tap a note. Drag up or down to change pitch, or sideways to move it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let selected, selected.voice == selectedVoice {
                if let rate = selected.pitch.first?.rate, rate > 0 {
                    Button(pitchFocus == nil ? "Focus pitch rows" : "Show all pitches") {
                        if pitchFocus == nil { pitchFocus = Int(SPCRollGrid.pitch(rate: rate, shift: shifts[selected.id] ?? 0).rounded()) }
                        else { pitchFocus = nil }
                    }.disabled(rendering)
                }
                HStack {
                    Text(String(format: "Pitch %+d st", shifts[selected.id] ?? 0)).monospacedDigit().accessibilityIdentifier("spc.pitchEdit")
                    Spacer()
                    Button("−1") { transpose(-1) }.accessibilityLabel("Transpose down one semitone")
                    Button("+1") { transpose(1) }.accessibilityLabel("Transpose up one semitone")
                }.buttonStyle(.borderless).disabled(rendering)
                Button("Change sound", systemImage: "pianokeys") {
                    if scope == .voice { scope = .note }
                    showSoundTools = true
                }
                    .disabled(rendering)
                noteTimingControls(selected, frames: Int(result.seconds * 32000))
            }
        }
    }

    private var previewSection: some View {
        Section("Playback & export") {
            Button("Change sound for this track", systemImage: "pianokeys") {
                scope = .voice; showSoundTools = true
            }.disabled(rendering)
            Button("Play edited preview") { Task { await preview(play: true) } }.disabled(!hasEdits || rendering)
            if editedAudio != nil { Button("Stop edited preview") { editedAudio?.stop() } }
            Button("Export edited WAV") { Task { await preview(play: false) } }.disabled(!hasEdits || rendering)
            Button("Save project", systemImage: "tray.and.arrow.down") {
                Task {
                    guard !rendering else { return }
                    rendering = true
                    defer { rendering = false }
                    savedHere = await player.saveToProjects()
                    if let error = player.error { issue = error }
                }
            }.disabled(rendering || player.busy)
            Button("Share editable copy", systemImage: "square.and.arrow.up") {
                Task {
                    do { share = try await player.saveSPCProject() }
                    catch { issue = error.localizedDescription }
                }
            }.disabled(rendering)
            if rendering { ProgressView("Working…") }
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
        let changed = groups.reduce(into: Set<Int>()) { $0.formUnion($1.ids) }
        player.soundFont = player.soundFont.keeping(player.soundFont.ids.subtracting(changed))
        invalidateSwaps()
    }

    private func invalidateSwaps() {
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
        DisclosureGroup("Fine-tune pitch matching") {
            Stepper("Reference note (MIDI): \(swapRoot)", value: $swapRoot, in: 0...127).disabled(rendering)
        }
        Menu("Apply Genesis FM to \(eligible.count) note(s)") {
            if patches.isEmpty { Text("Save an instrument from a Genesis song first") }
            ForEach(patches) { patch in
                Button(patch.name) {
                    let group = StudioFMGroup(ids: eligible, instrument: patch, root: swapRoot)
                    changeSwaps(StudioFMGroup.applying(group, to: player.fmGroups))
                }
            }
        }.disabled(eligible.isEmpty || rendering)
        Button("Assign SoundFont to \(eligible.count) note(s)") {
            soundFontSelection = SoundFontSelection(chosen: eligible, available: Set(result.notes.map(\.id)), root: swapRoot)
        }.disabled(eligible.isEmpty || rendering)
        let selectedSoundFont = Set(target.map(\.id)).intersection(player.soundFont.ids)
        if !selectedSoundFont.isEmpty {
            Button("Clear SoundFont in this selection") {
                player.soundFont = player.soundFont.keeping(player.soundFont.ids.subtracting(selectedSoundFont))
                invalidateSwaps()
            }.disabled(rendering)
        }
        if !player.soundFont.groups.isEmpty {
            Text("SoundFont notes: \(player.soundFont.ids.count)").font(.caption).accessibilityIdentifier("spc.sf2.assignments")
            Button("Clear all SoundFont swaps", role: .destructive) {
                player.soundFont = SoundFontArrangement()
                invalidateSwaps()
            }.disabled(rendering)
        }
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
        Section("Samples from this song") {
            Text("Save a sample as an instrument to use in another song.").font(.caption).foregroundStyle(.secondary)
            if result.samples.isEmpty { Text("No complete samples found") }
            if let sampleSaved { Text(sampleSaved).foregroundStyle(.secondary) }
            ForEach(result.samples) { sample in
                HStack {
                    Button {
                        editBRR = draft(sample)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Sample \(sample.id)", systemImage: "waveform")
                              .foregroundStyle(.primary)
                            let count = (sample.brr.count / 9) * 16
                            let loop = sample.loopByteOffset == nil ? "One-shot" : "Looping"
                            Text("\(count) samples · \(loop)").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint("Edit and save this instrument")
                    .accessibilityIdentifier("brr.source.\(sample.id)")
                    Menu {
                        Button("Save original instrument") {
                            let original = draft(sample)
                            if BRRInstrument.library(savedBRR).contains(where: {
                                $0.shape == nil && $0.brr == original.brr && $0.loopByteOffset == original.loopByteOffset
                            }) { sampleSaved = "That original sample is already in your library" }
                            else {
                                do { try save(original) } catch { sampleSaved = error.localizedDescription }
                            }
                        }
                        Button("Share raw BRR") {
                            do { sampleShare = try prepareSample(sample) }
                            catch { sampleSaved = error.localizedDescription }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("More options for sample \(sample.id)")
                }
            }
        }
    }

    private var brrLibrarySection: some View {
        Section("Saved SNES instruments") {
            let library = BRRInstrument.library(savedBRR)
            if library.isEmpty { Text("Saved samples are available in Genesis arrangements.") }
            ForEach(library) { entry in
                Button { editBRR = entry } label: { Label(entry.name, systemImage: "slider.horizontal.3") }
            }
        }
    }

    private func voiceRoll(_ notes: [SPCVoiceNote], seconds: Double) -> some View {
        let frames = max(1,Int(seconds*32000))
        let shown = timelineZoom > 0 ? min(frames,timelineZoom*32000) : frames
        let origin = min(frames-shown,max(0,Int(timelineStart*32000)))
        let visible = notes.filter {
            let span = noteSpan($0, frames: frames)
            return span.lowerBound < origin+shown && span.upperBound > origin
        }
        let grid = SPCRollGrid(pitches: visible.flatMap { note in
            note.pitch.filter { $0.rate > 0 }.map { SPCRollGrid.pitch(rate:$0.rate,shift:shifts[note.id] ?? 0) }
        }, focus: pitchFocus)
        return Canvas { context,size in
            paintRoll(visible, context: context, size: size, grid: grid, frames: frames, origin: origin, shown: shown)
        }
        .frame(height: SPCRollGrid.plotHeight)
        .overlay {
            GeometryReader { geometry in
                let width = Double(geometry.size.width)
                SPCRollTouch(
                    accepts: { p, axis in rollAccepts(p,axis:axis,width:width,grid:grid,frames:frames,origin:origin,shown:shown) },
                    tapped: { p in rollSelect(p,notes:visible,width:width,frames:frames,origin:origin,shown:shown) },
                    dragged: { axis, distance, ended in
                        let drag = grid.edit(axis:axis,dx:Double(distance.x),dy:Double(distance.y),
                                             framesPerPoint:Double(shown)/max(1,width-SPCRollGrid.labelWidth),
                                             initialShift:selected.map { shifts[$0.id] ?? 0 } ?? 0)
                        if ended {
                            dragPreview = nil
                            guard let selected else { return }
                            switch drag {
                            case .time(let move): if move != 0 { retime(selected,move:move) }
                            case .pitch(let delta): transpose(delta)
                            }
                        } else { dragPreview = drag }
                    },
                    cancelled: { dragPreview = nil }
                )
                .accessibilityHidden(true)
            }
        }
        .background(.quaternary)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SNES piano roll")
        .accessibilityIdentifier("spc.roll")
    }

    private func noteSpan(_ note: SPCVoiceNote, frames: Int) -> Range<Int> {
        (timing[note.id] ?? SPCTimingEdit()).bounds(note,frames:frames)
    }

    private func paintedPitch(_ note: SPCVoiceNote, localFrame: Int, extra: Int = 0) -> Double {
        let clock = note.start + Int64(max(0,localFrame))*32
        let rate = note.pitch.last { $0.clock <= clock }?.rate ?? note.pitch.first?.rate ?? 0
        return SPCRollGrid.pitch(rate:rate,shift:(shifts[note.id] ?? 0)+extra)
    }

    private func paintRoll(_ notes: [SPCVoiceNote], context: GraphicsContext, size: CGSize, grid: SPCRollGrid,
                           frames: Int, origin: Int, shown: Int) {
        let left = CGFloat(SPCRollGrid.labelWidth), width = max(1,size.width-left)
        func x(_ tick: Int) -> CGFloat { left + CGFloat(tick-origin)/CGFloat(shown)*width }
        let swapped = swapIDs
        for row in grid.rows {
            let isOctave = row % 12 == 0
            if grid.rowHeight < 1 && !isOctave { continue }
            let y = CGFloat(grid.y(Double(row)))
            var line = Path()
            line.move(to:CGPoint(x:left,y:y))
            line.addLine(to:CGPoint(x:size.width,y:y))
            context.stroke(line,with:.color(.secondary.opacity(isOctave ? 0.55 : 0.22)),lineWidth:isOctave ? 0.8 : 0.45)
            if isOctave || (grid.rowHeight >= 12 && row % 2 == 0) {
                let label = Text(row > 0 ? "+\(row)" : "\(row)").font(.system(size:9,design:.monospaced)).foregroundStyle(.secondary)
                context.draw(label,at:CGPoint(x:left-4,y:y),anchor:.trailing)
            }
        }
        var plot = context
        plot.clip(to:Path(CGRect(x:left,y:0,width:width,height:size.height)))
        for note in notes {
            let edit = timing[note.id] ?? SPCTimingEdit()
            var moved = 0, transpose = 0
            if note.id == selected?.id {
                switch dragPreview {
                case .time(let delta): moved=delta
                case .pitch(let delta): transpose=delta
                case nil: break
                }
            }
            let span = edit.updated(note,frames:frames,move:moved).bounds(note,frames:frames)
            guard span.lowerBound < origin+shown, span.upperBound > origin else { continue }
            let shift = (shifts[note.id] ?? 0)+transpose
            var last = note.pitch.first?.rate ?? 0
            var path = Path()
            func y(_ rate: Int) -> CGFloat { CGFloat(grid.y(SPCRollGrid.pitch(rate:rate,shift:shift))) }
            path.move(to:CGPoint(x:x(span.lowerBound),y:y(last)))
            for point in note.pitch.dropFirst() {
                let local = Int((point.clock-note.start)/32)
                if local >= span.count { break }
                last=point.rate
                path.addLine(to:CGPoint(x:x(span.lowerBound+local),y:y(last)))
            }
            path.addLine(to:CGPoint(x:max(x(span.lowerBound)+1,x(span.upperBound)),y:y(last)))
            let highlighted = selected?.id == note.id
            let hue: Color = highlighted ? .yellow : (swapped.contains(note.id) ? .purple : .teal)
            plot.stroke(path,with:.color(hue),lineWidth:highlighted ? 3 : 2)
        }
    }

    private func rollAccepts(_ point: CGPoint, axis: SPCRollGrid.Axis, width: Double, grid: SPCRollGrid,
                             frames: Int, origin: Int, shown: Int) -> Bool {
        guard !rendering, let selected, selected.voice == selectedVoice, Double(point.x) >= SPCRollGrid.labelWidth else { return false }
        let frame = SPCRollGrid.frame(at:Double(point.x),width:width,origin:origin,visibleFrames:shown)
        let span = noteSpan(selected,frames:frames)
        let tolerance = Int(10*Double(shown)/max(1,width-SPCRollGrid.labelWidth))
        guard frame >= span.lowerBound-tolerance, frame <= span.upperBound+tolerance else { return false }
        switch axis {
        case .time: return !swapIDs.contains(selected.id)
        case .pitch:
            guard (selected.pitch.first?.rate ?? 0) > 0 else { return false }
            let y = grid.y(paintedPitch(selected,localFrame:min(span.count-1,frame-span.lowerBound)))
            return abs(Double(point.y)-y) <= max(14,min(28,grid.rowHeight*1.3))
        }
    }

    private func rollSelect(_ point: CGPoint, notes: [SPCVoiceNote], width: Double,
                            frames: Int, origin: Int, shown: Int) {
        guard !rendering, Double(point.x) >= SPCRollGrid.labelWidth else { return }
        let frame = SPCRollGrid.frame(at:Double(point.x),width:width,origin:origin,visibleFrames:shown)
        selected=notes.last { noteSpan($0,frames:frames).contains(frame) }
            ?? notes.min { abs(noteSpan($0,frames:frames).lowerBound-frame) < abs(noteSpan($1,frames:frames).lowerBound-frame) }
        if pitchFocus != nil, let selected, (selected.pitch.first?.rate ?? 0) > 0 {
            pitchFocus = Int(paintedPitch(selected,localFrame:0).rounded())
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
