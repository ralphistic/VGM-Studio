import SwiftUI
import UIKit

private let trackColors: [UIColor] = [.systemPink,.systemBlue,.systemGreen,.systemPurple,.systemOrange,.systemTeal,.systemBrown,.systemGray]
enum RollTool: String, CaseIterable { case move = "Move", box = "Box", resize = "Resize", pan = "Pan" }

struct PianoRoll: View {
    @ObservedObject var player: Player
    let score: FMScore
    private let populatedChannels: Set<Int>
    init(player: Player, score: FMScore) {
        self.player = player
        self.score = score
        populatedChannels = Set(score.notes.map(\.channel))
    }
    @State private var selected = Set<Int>()
    @State private var showInstruments = false
    @AppStorage("vgm.fm.library.v1") private var savedInstruments: Data = Data()
    @State private var share: StudioShare?
    @State private var savedHere = false
    @State private var noteRows: [FMNote]?
    @State private var showBRR = false
    @State private var showSoundFont = false
    @State private var showMixer = false
    @State private var showLaneSizing = false
    @State private var showEmptyTracks = false
    @State private var focus: Int? = nil
    @State private var arrangement = true
    @State private var multi = false
    @State private var tool: RollTool = .move
    @State private var fit = 0
    @State private var follow = true
    @State private var heightTrack: Int? = nil
    @State private var undoStack: [[FMNote]] = []
    @State private var redoStack: [[FMNote]] = []
    private var visible: [FMNote] {
        guard let focus else { return player.editedNotes }
        return player.editedNotes.filter { $0.channel == focus || (focus == 7 && $0.channel >= 8) }
    }
    private var displayOrder: [Int] {
        let subset = player.layout.order.filter { id in
            let permitted = focus == nil || focus == id || (focus == 7 && id >= 8)
            return permitted && (showEmptyTracks || populatedChannels.contains(id))
        }
        return subset.isEmpty ? player.layout.order : subset
    }

    private func showTrack(_ id: Int) -> Bool {
        showEmptyTracks || populatedChannels.contains(id) || (id == 7 && populatedChannels.contains { $0 >= 8 })
    }

    private var canChangeSound: Bool { player.editedNotes.contains { selected.contains($0.id) && (0..<6).contains($0.channel) } }
    private var selectionLabel: String {
        guard selected.count == 1, let id = selected.first,
              let note = player.editedNotes.first(where: { $0.id == id }),
              RollMath.pitched(note.channel) else { return "\(selected.count)" }
        return pitchLabel(note)
    }
    private func pitchLabel(_ note: FMNote) -> String {
        guard RollMath.pitched(note.channel) else { return "Percussion" }
        let midi = min(127,max(0,Int(note.pitch.rounded()) + note.shift))
        let names = ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"]
        return names[midi % 12] + String(midi / 12 - 1)
    }
    private func browseNotes() {
        noteRows = visible.sorted { $0.start + $0.offset < $1.start + $1.offset }
    }
    private func browseRow(_ note: FMNote) -> StudioNoteBrowser.Row {
        let track = note.channel < 6 ? "FM \(note.channel + 1)" : note.channel == 6 ? "PCM" : "PSG \(note.channel - 7)"
        let time = String(format: "%.2f seconds", Double(note.start + note.offset) / 44_100)
        return StudioNoteBrowser.Row(id: note.id, title: pitchLabel(note), detail: track + " · " + time)
    }
    private var seconds: Double { max(1,max(Double(score.duration)/44100,player.duration)) }
    private func record(_ old:[FMNote]) {
        guard old != player.editedNotes else {return}
        undoStack.append(old);if undoStack.count>40 {undoStack.removeFirst()};redoStack=[]
    }
    private func change(dt:Int=0,dp:Int=0,resize:Int=0) {
        let old=player.editedNotes
        if player.playing {player.toggle()}
        player.editedNotes=RollMath.transform(old,ids:selected,dt:dt,dp:dp,resize:resize)
        record(old)
    }
    var body: some View {
        VStack(spacing:8) {
            HStack {
                Button { if player.playing {player.toggle()} else {Task{await player.playArrangement()}} } label:{
                    Image(systemName:player.playing ? "pause.fill":"play.fill").frame(width:28,height:30)
                }.accessibilityLabel(player.playing ? "Pause arrangement" : "Play arrangement").disabled(player.busy)
                Button {player.stop()} label:{Image(systemName:"stop.fill").frame(width:24,height:30)}
                    .accessibilityLabel("Stop arrangement")
                Text(StudioTheme.time(player.position) + " / " + StudioTheme.time(seconds))
                    .monospacedDigit().font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Fit"){fit+=1}
                Toggle("Follow",isOn:$follow).toggleStyle(.button)
            }.buttonStyle(.bordered)
            Picker("View",selection:$arrangement){Text("Arrangement").tag(true);Text("Piano roll").tag(false)}.pickerStyle(.segmented)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:6) {
                    Button("All tracks"){focus=nil;selected=[]}.buttonStyle(.borderedProminent).tint(focus == nil ? StudioTheme.accent:.secondary)
                    ForEach(Array(player.voices.enumerated()).filter { showTrack($0.offset) },id:\.offset){i,name in
                        Button { focus = focus == i ? nil : i; selected = [] } label: {
                            Text(name).font(.caption.weight(.semibold))
                        }.buttonStyle(.bordered)
                            .tint(focus == i ? StudioTheme.accent : .secondary)
                            .accessibilityAddTraits(focus == i ? .isSelected : [])
                    }

                }
            }
            HStack {
                Button{if let old=undoStack.popLast(){if player.playing{player.toggle()};redoStack.append(player.editedNotes);player.editedNotes=old;selected=[]}} label:{Image(systemName:"arrow.uturn.backward")}.accessibilityLabel("Undo").disabled(undoStack.isEmpty)
                Button{if let next=redoStack.popLast(){if player.playing{player.toggle()};undoStack.append(player.editedNotes);player.editedNotes=next;selected=[]}} label:{Image(systemName:"arrow.uturn.forward")}.accessibilityLabel("Redo").disabled(redoStack.isEmpty)
                Menu {
                    Button("Browse notes", systemImage: "list.bullet") { browseNotes() }
                    Picker("Gesture", selection: $tool) {
                        ForEach(RollTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Select multiple notes", isOn: $multi)
                    if !selected.isEmpty { Button("Clear selection") { selected = [] } }
                } label: { Label(tool == .move ? "Tools" : tool.rawValue, systemImage: "cursorarrow.rays") }
                Button("All"){selected=Set(visible.map{$0.id})}.accessibilityHint("Select all visible notes")
                Spacer()
                Text(selectionLabel).font(.caption.monospacedDigit()).accessibilityIdentifier("vgm.selection")
            }.buttonStyle(.bordered).font(.caption)
            if arrangement && showLaneSizing {
                HStack {
                    Menu {
                        Button("All lanes"){heightTrack=nil}
                        ForEach(player.layout.order,id:\.self){i in
                            Button(i<6 ? "FM \(i+1)" : i==6 ? "PCM" : "PSG \(i-7)"){heightTrack=i}
                        }
                    } label: {
                        Label(heightTrack.map{$0<6 ? "FM \($0+1)" : $0==6 ? "PCM" : "PSG \($0-7)"} ?? "All lanes",systemImage:"arrow.up.and.down").font(.caption.bold())
                    }.buttonStyle(.bordered)
                    Slider(value:Binding(get:{heightTrack.map{player.layout.laneHeights[$0] ?? 1} ?? player.layout.height},set:{value in if let i=heightTrack {player.layout.laneHeights[i]=value}else{player.layout.height=value}}),in:0.5...3)
                    Button("Reset"){player.layout.height=1;player.layout.laneHeights=[:]}.font(.caption)
                }
            }
            RollSurface(heightTrack:heightTrack,chooseHeightTrack:{heightTrack=$0},seeking:player.seeking,order:displayOrder,laneHeight:player.layout.height,laneHeights:player.layout.laneHeights,reorder:{from,to in player.layout.order=RollMath.reorder(player.layout.order,from:from,to:to)},notes:visible,selected:selected,arrangement:arrangement,seconds:seconds,position:player.position,playing:player.playing,follow:follow,fit:fit,tool:tool,multi:multi,muted:player.muted,soloed:player.soloed,select:{selected=$0},seek:{player.seek($0)},edit:{dt,dp,len in change(dt:dt,dp:dp,resize:len)},mute:{player.mute($0)},solo:{player.solo($0)})
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:8))
                .clipped()
                .accessibilityLabel("Piano roll")
                .accessibilityAction(named: Text("Browse notes")) { browseNotes() }
            HStack {
                if selected.isEmpty {
                    Text("Tap a note to edit its pitch or sound.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Button("−1") { change(dp:-1) }.accessibilityLabel("Pitch down one semitone")
                    Button("+1") { change(dp:1) }.accessibilityLabel("Pitch up one semitone")
                        .accessibilityIdentifier("vgm.transposeUp")
                    Menu("Change sound") {
                        Button("Edit Genesis FM") { showInstruments = true }
                        Button("Use an SNES instrument") { showBRR = true }
                        Button("Assign SoundFont preset") { showSoundFont = true }
                    }.disabled(!canChangeSound || player.busy)
                }
                Spacer(minLength: 2)
                Menu("More") {
                    Button("Save project", systemImage: "tray.and.arrow.down") {
                        Task { savedHere = await player.saveToProjects() }
                    }
                    Button("Share editable copy", systemImage: "square.and.arrow.up") {
                        Task { share = await player.prepareExport(project: true) }
                    }
                    Button("Export edited WAV") { Task { share = await player.prepareExport(project: false) } }
                    if !player.brrGroups.isEmpty {
                        Button("Clear swaps on selected notes") {
                            player.stop()
                            player.brrGroups = StudioBRRAssignment.removing(selected, from: player.brrGroups)
                        }.disabled(selected.isEmpty)
                        Button("Clear all SNES swaps", role: .destructive) { player.stop(); player.brrGroups = [] }
                    }
                    if !player.soundFont.groups.isEmpty {
                        Button("Clear SoundFont on selected notes") {
                            player.stop()
                            player.soundFont = player.soundFont.keeping(player.soundFont.ids.subtracting(selected))
                        }.disabled(selected.isDisjoint(with: player.soundFont.ids))
                        Button("Clear all SoundFont swaps", role: .destructive) {
                            player.stop(); player.soundFont = SoundFontArrangement()
                        }
                    }
                    if !selected.isEmpty {
                        Button("Nudge earlier") { change(dt:-441) }
                        Button("Nudge later") { change(dt:441) }
                        Button("Delete selected notes", role: .destructive) {
                            let old = player.editedNotes
                            if player.playing { player.toggle() }
                            player.editedNotes.removeAll { selected.contains($0.id) }
                            record(old); selected = []
                        }
                    }
                    Button("Restore original playback") { player.restoreOriginal() }
                    Button("Reset all edits"){let old=player.editedNotes; if player.playing{player.toggle()};player.editedNotes=score.notes;record(old);selected=[]}
                    Button("Export original WAV") { Task { share = await player.shareOriginal() } }
                    Toggle("Show empty tracks", isOn: $showEmptyTracks)
                    Button(showLaneSizing ? "Hide track height" : "Track height") { showLaneSizing.toggle() }
                    Button("Open mixer") { showMixer = true }
                }.disabled(player.busy)
            }.buttonStyle(.bordered).font(.caption)
            if !player.soundFont.groups.isEmpty {
                Text("SoundFont notes: \(player.soundFont.ids.count)").font(.caption).accessibilityIdentifier("sf2.assignments")
            }
            if player.busy {ProgressView(player.importStatus).font(.caption)}
            if let error=player.error {Text(error).font(.caption).foregroundStyle(.red)}
            Text(tool == .box ? "Drag a box around the notes you want." : tool == .pan ? "Drag to move around the timeline." : "Pinch to zoom. Drag a note to move it.").font(.caption2).foregroundStyle(.secondary)
        }.padding(10).tint(StudioTheme.accent).navigationTitle("Arrangement").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showMixer = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Mixer")
            }
        }
        .alert("Project saved", isPresented: $savedHere) {
            Button("OK", role: .cancel) {}
        } message: { Text("Open it anytime from Projects.") }
        .sheet(isPresented: Binding(get: { noteRows != nil }, set: { if !$0 { noteRows = nil } })) {
            let loaded = noteRows ?? []
            StudioNoteBrowser(count: loaded.count, rowAt: { browseRow(loaded[$0]) }) { selected = [$0] }
        }
        .sheet(isPresented: $showMixer) { StudioMixer(player: player) }
        .sheet(item: $share) { item in StudioShareSheet(url: item.url) }
        .sheet(isPresented: $showSoundFont) { SoundFontSwapView(player: player, ids: selected) }
        .sheet(isPresented: $showBRR) { BRRReplacementView(player: player, ids: selected) }
        .sheet(isPresented:$showInstruments) {
            FMInstrumentEditor(extracted:FMInstrument.extract(score.notes),initial:player.editedNotes.first{selected.contains($0.id) && (0..<6).contains($0.channel)}.map{FMInstrument(name:"Selected patch",patch:$0.patch)},saved:$savedInstruments,apply:{ instrument in
                let old=player.editedNotes
                if player.playing {player.toggle()}
                player.editedNotes=instrument.applying(to:old,ids:selected)
                record(old)
                showInstruments=false
            })
        }
    }
}

struct RollSurface: UIViewRepresentable {
    var heightTrack:Int?;var chooseHeightTrack:(Int)->Void;var seeking:Bool
    var order:[Int];var laneHeight:Double;var laneHeights:[Int:Double];var reorder:(Int,Int)->Void
    var notes:[FMNote];var selected:Set<Int>;var arrangement:Bool;var seconds:Double;var position:Double;var playing:Bool;var follow:Bool;var fit:Int;var tool:RollTool;var multi:Bool
    var muted:Set<Int>;var soloed:Set<Int>
    var select:(Set<Int>)->Void;var seek:(Double)->Void;var edit:(Int,Int,Int)->Void;var mute:(Int)->Void;var solo:(Int)->Void
    func makeUIView(context:Context)->RollCanvas {RollCanvas()}
    func updateUIView(_ view:RollCanvas,context:Context){view.update(self)}
}

// One view owns drawing and hit testing; no overlapping SwiftUI gestures or offset hit regions.
final class RollCanvas: UIView, UIGestureRecognizerDelegate {
    private var model: RollSurface?
    private var sx:CGFloat=10, sy:CGFloat=10, ox:CGFloat=0, oy:CGFloat=0
    private let left:CGFloat=68, top:CGFloat=26
    private var lastFit = -1
    private var lastMode:Bool?
    private var dragOrigin:CGPoint?, dragEnd:CGPoint?, dragIDs=Set<Int>()
    private var panMode:RollTool = .pan
    private var scrubbing=false
    private var previewPosition:Double?
    private var reorderFrom:Int?
    private var reorderTo:Int?
    private var liftedY:CGFloat?
    private var liftOffset:CGFloat=0
    private var playheadLayer=CALayer()
    private var handleLayer=CALayer()
    private func timeAt(_ x:CGFloat)->Double {min(model?.seconds ?? 0,max(0,Double((x-left+ox)/sx)))}
    private func laneSize(_ id:Int)->CGFloat {sy*CGFloat(model?.laneHeight ?? 1)*CGFloat(model?.laneHeights[id] ?? 1)}
    private func laneY(_ id:Int)->CGFloat {top-oy+(model?.order.prefix(while:{$0 != id}).reduce(CGFloat(0)){$0+laneSize($1)} ?? 0)}
    private func laneAt(_ y:CGFloat)->Int? {model?.order.first{y>=laneY($0) && y<laneY($0)+laneSize($0)}}
    private var pitchRanges:[Int:ClosedRange<Int>]=[:]
    private var viewportNotes = RollViewport([])
    private var dragStep:CGFloat?
    private func dragEdit(from start:CGPoint,to end:CGPoint)->(dt:Int,dp:Int,resize:Int) {
        let samples=Int((Double((end.x-start.x)/sx)*44100).rounded())
        if panMode == .resize {return (0,0,samples)}
        return (samples,dragStep.map{RollMath.pitchDelta(end.y-start.y,step:$0)} ?? 0,0)
    }
    private var pinchActive=false
    private var pinchContent=CGPoint.zero, pinchScale=CGPoint.zero
    private var lastSize=CGSize.zero
    override init(frame:CGRect) {
        super.init(frame:frame)
        isOpaque=true;isMultipleTouchEnabled=true
        let tap=UITapGestureRecognizer(target:self,action:#selector(tapped(_:)))
        let pan=UIPanGestureRecognizer(target:self,action:#selector(panned(_:)))
        pan.maximumNumberOfTouches=1
        let pinch=UIPinchGestureRecognizer(target:self,action:#selector(pinched(_:)))
        playheadLayer.backgroundColor=UIColor.systemRed.cgColor;handleLayer.backgroundColor=UIColor.systemRed.cgColor
        layer.addSublayer(playheadLayer);layer.addSublayer(handleLayer)
        tap.require(toFail:pan)
        for g in [tap,pan,pinch] {g.delegate=self;addGestureRecognizer(g)}
    }
    required init?(coder:NSCoder){fatalError("init(coder:) unsupported")}
    func update(_ m:RollSurface) {
        let previousModel=model,oldOffset=ox
        let reset=lastFit != m.fit || lastMode != m.arrangement || previousModel?.order.count != m.order.count
        model=m;lastFit=m.fit;lastMode=m.arrangement
        let notesChanged = previousModel?.notes != m.notes
        if notesChanged { viewportNotes = RollViewport(m.notes) }
        if reset || notesChanged {
            for i in m.order where RollMath.pitched(i) {
                let pitches=m.notes.filter{$0.channel==i}.map{Int($0.pitch.rounded())+$0.shift}
                let range=RollMath.pitchRange(pitches)
                if reset || pitchRanges[i]==nil {pitchRanges[i]=range}
                else if let old=pitchRanges[i] {pitchRanges[i]=min(old.lowerBound,range.lowerBound)...max(old.upperBound,range.upperBound)}
            }
        }
        if !scrubbing && !m.seeking {previewPosition=nil}
        clamp()
        if reset {fitAll()}
        if m.follow && m.playing && dragOrigin==nil && !pinchActive && previewPosition==nil {
            let x=left+CGFloat(m.position)*sx-ox
            if x>bounds.width-30 || x<left {ox=CGFloat(m.position)*sx-(bounds.width-left)*0.25;clamp()}
        }
        updatePlayhead()
        if reset || previousModel == nil || reorderFrom != nil {setNeedsDisplay()}
        else if let old=previousModel, notesChanged || old.selected != m.selected || old.order != m.order || old.laneHeight != m.laneHeight || old.laneHeights != m.laneHeights || old.heightTrack != m.heightTrack || old.muted != m.muted || old.soloed != m.soloed || oldOffset != ox {setNeedsDisplay()}
    }
    private func updatePlayhead(){
        guard let m=model else{return}
        let x=left+CGFloat(previewPosition ?? m.position)*sx-ox
        CATransaction.begin();CATransaction.setDisableActions(true)
        let visible=x>=left && x<=bounds.width
        playheadLayer.isHidden = !visible;handleLayer.isHidden = !visible
        playheadLayer.frame=CGRect(x:x-0.75,y:top,width:1.5,height:height)
        handleLayer.frame=CGRect(x:x-3,y:top-7,width:6,height:7)
        CATransaction.commit()
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        if bounds.size != lastSize {let first=lastSize == .zero;lastSize=bounds.size;if first{fitAll()}else{clamp()};setNeedsDisplay();updatePlayhead()}
    }
    private var width:CGFloat{max(1,bounds.width-left)}
    private var height:CGFloat{max(1,bounds.height-top)}
    private var contentHeight:CGFloat{(model?.arrangement ?? true) ? (model?.order.reduce(CGFloat(0)){$0+laneSize($1)} ?? 8*sy):128*sy}
    private var contentWidth:CGFloat{CGFloat(model?.seconds ?? 60)*sx}
    private func fitAll(){
        guard let m=model else{return}
        sx=width/CGFloat(m.seconds);ox=0;oy=0
        if m.arrangement {sy=height/CGFloat(m.order.count)} else {
            let pitches=m.notes.map{Int($0.pitch.rounded())+$0.shift}
            let lo=max(0,(pitches.min() ?? 48)-3),hi=min(127,(pitches.max() ?? 72)+3)
            sy=max(3,height/CGFloat(max(12,hi-lo+1)));oy=CGFloat(127-hi)*sy
        }
        clamp()
    }
    private func clamp(){ox=RollMath.clampOffset(ox,extent:contentWidth,viewport:width);oy=RollMath.clampOffset(oy,extent:contentHeight,viewport:height)}
    private func rect(_ n:FMNote)->CGRect {
        let x=left+CGFloat(n.start+n.offset)/44100*sx-ox
        let w=max(2,CGFloat(n.end-n.start+n.resize)/44100*sx)
        let pitch=CGFloat(Int(n.pitch.rounded())+n.shift)
        if model?.arrangement == true {
            let lane=laneSize(n.channel)
            guard RollMath.pitched(n.channel) else {return CGRect(x:x,y:laneY(n.channel)+lane*0.2,width:w,height:max(2,lane*0.6))}
            let range=pitchRanges[n.channel] ?? 48...72
            let step=RollMath.semitoneHeight(range,height:lane),h=max(1,min(step,step*0.85))
            return CGRect(x:x,y:laneY(n.channel)+RollMath.pitchY(Int(pitch),range:range,height:lane)-h/2,width:w,height:h)
        }
        return CGRect(x:x,y:top+(127-pitch)*sy-oy,width:w,height:max(2,sy-1))
    }
    private func notesInView(from minimum: CGFloat, through maximum: CGFloat, padding: CGFloat) -> [FMNote] {
        guard let m = model else { return [] }
        let start = Double((minimum - padding - left + ox) / sx)
        let end = Double((maximum + padding - left + ox) / sx)
        return viewportNotes.indices(from: start, through: end).map { m.notes[$0] }
    }
    private func hit(_ p:CGPoint)->FMNote? {
        guard model != nil,p.x>=left,p.y>=top else{return nil}
        let near = notesInView(from: p.x, through: p.x, padding: 8)
        guard let id=RollMath.hit(p,rects:near.map{($0.id,rect($0))}) else{return nil}
        return near.first{$0.id==id}
    }
    private func drawText(_ text:String,_ p:CGPoint,_ color:UIColor = .secondaryLabel,_ size:CGFloat=10) {
        (text as NSString).draw(at:p,withAttributes:[.font:UIFont.monospacedSystemFont(ofSize:size,weight:.regular),.foregroundColor:color])
    }
    override func draw(_ rect:CGRect) {
        guard let m=model,let ctx=UIGraphicsGetCurrentContext() else{return}
        UIColor.secondarySystemBackground.setFill();ctx.fill(bounds)
        let viewport=CGRect(x:left,y:top,width:width,height:height)
        ctx.saveGState();ctx.clip(to:viewport)
        let rows=m.arrangement ? m.order.count:128
        for i in 0..<rows {
            let id=m.arrangement ? m.order[i]:i
            let y=m.arrangement ? laneY(id):top+CGFloat(i)*sy-oy
            let h=m.arrangement ? laneSize(id):sy
            guard y+h>=top,y<bounds.height else{continue}
            UIColor.label.withAlphaComponent(i%2==0 ? 0.055:0.015).setFill()
            ctx.fill(CGRect(x:left,y:y,width:width,height:h))
            if m.arrangement,let range=pitchRanges[id],RollMath.pitched(id) {
                let step=RollMath.semitoneHeight(range,height:h)
                for pitch in range {
                    let line=y+RollMath.pitchY(pitch,range:range,height:h)
                    if line<top || line>bounds.height {continue}
                    if step*contentScaleFactor<1 && pitch%12 != 0 {continue}
                    ctx.setStrokeColor(UIColor.label.withAlphaComponent(pitch%12==0 ? 0.30:0.12).cgColor);ctx.setLineWidth(pitch%12==0 ? 0.8:0.3)
                    ctx.move(to:CGPoint(x:left,y:line));ctx.addLine(to:CGPoint(x:bounds.width,y:line));ctx.strokePath()
                    if pitch%12==0 && step>=1.5 {drawText("C\(pitch/12-1)",CGPoint(x:left+2,y:line-10),.secondaryLabel,8)}
                }
            }
        }
        let step:Double=sx<4 ? 15:sx<12 ? 5:sx<40 ? 2:sx<150 ? 1:0.25
        ctx.setStrokeColor(UIColor.separator.cgColor);ctx.setLineWidth(0.5)
        let firstTick = floor(timeAt(left) / step) * step
        let lastTick = max(firstTick, timeAt(bounds.width))
        for t in stride(from:firstTick,through:lastTick,by:step) {
            let x=left+CGFloat(t)*sx-ox
            if x>=left && x<bounds.width {ctx.move(to:CGPoint(x:x,y:top));ctx.addLine(to:CGPoint(x:x,y:bounds.height))}
        }
        ctx.strokePath()
        let previewNotes:[FMNote]
        if let a=dragOrigin,let b=dragEnd,panMode == .move || panMode == .resize {
            let edit=dragEdit(from:a,to:b)
            previewNotes=RollMath.transform(m.notes,ids:dragIDs,dt:edit.dt,dp:edit.dp,resize:edit.resize)
        } else {previewNotes = notesInView(from: left, through: bounds.width, padding: 2)}
        for n in previewNotes {
            let r=self.rect(n)
            if m.arrangement && reorderFrom==n.channel {continue}
            if !r.intersects(viewport){continue}
            let dim=m.muted.contains(min(7,n.channel)) || (!m.soloed.isEmpty && !m.soloed.contains(min(7,n.channel)))
            let color=m.selected.contains(n.id) ? UIColor.systemYellow:trackColors[n.channel%8]
            color.withAlphaComponent(dim ? 0.25:0.95).setFill();ctx.fill(r)
            if m.selected.contains(n.id){UIColor.label.setStroke();ctx.stroke(r,width:1)}
        }
        if panMode == .box,let a=dragOrigin,let b=dragEnd {
            let box=CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
            UIColor.systemBlue.withAlphaComponent(0.2).setFill();ctx.fill(box)
            UIColor.systemBlue.setStroke();ctx.stroke(box,width:1)
        }

        ctx.restoreGState()
        UIColor.systemBackground.setFill();ctx.fill(CGRect(x:0,y:0,width:left,height:bounds.height));ctx.fill(CGRect(x:0,y:0,width:bounds.width,height:top))
        for t in stride(from:firstTick,through:lastTick,by:step) {
            let x=left+CGFloat(t)*sx-ox
            if x>=left && x<bounds.width {drawText(String(format:step<1 ? "%.2f":"%.0f",t),CGPoint(x:x+2,y:5))}
        }
        if m.arrangement {
            for i in m.order {
                let y=laneY(i),h=laneSize(i)
                guard y>=top-1,y<bounds.height else{continue}
                if m.heightTrack==i {UIColor.systemBlue.withAlphaComponent(0.18).setFill();ctx.fill(CGRect(x:0,y:y,width:left,height:h))}
                if reorderFrom==i {UIColor.label.withAlphaComponent(0.08).setFill();ctx.fill(CGRect(x:0,y:y,width:left,height:h));continue}
                if reorderTo==i {UIColor.systemBlue.withAlphaComponent(0.35).setFill();ctx.fill(CGRect(x:0,y:y,width:left,height:h))}
                let name=i<6 ? "FM\(i+1)":i==6 ? "PCM":"PSG\(i-7)"
                drawText(name,CGPoint(x:4,y:y+2),trackColors[i%8])
                if h>=16 {
                    drawText("M",CGPoint(x:35,y:y+h/2-5),m.muted.contains(min(7,i)) ? .systemOrange:.secondaryLabel)
                    drawText("S",CGPoint(x:52,y:y+h/2-5),m.soloed.contains(min(7,i)) ? .systemYellow:.secondaryLabel)
                }
            }
        } else {
            for i in 0..<128 {
                let y=top+CGFloat(i)*sy-oy
                if y>=top && y<bounds.height && (127-i)%12==0 {drawText("C\((127-i)/12-1)",CGPoint(x:8,y:y))}
            }
        }
        if let id=reorderFrom,let y=liftedY {
            let h=laneSize(id),r=CGRect(x:2,y:y,width:bounds.width-4,height:h)
            ctx.saveGState();ctx.clip(to:CGRect(x:0,y:top,width:bounds.width,height:height))
            ctx.setShadow(offset:CGSize(width:0,height:3),blur:8,color:UIColor.black.withAlphaComponent(0.5).cgColor)
            UIColor.systemBackground.setFill();ctx.fill(r);ctx.setShadow(offset:.zero,blur:0)
            trackColors[id%8].withAlphaComponent(0.25).setFill();ctx.fill(r)
            trackColors[id%8].setStroke();ctx.stroke(r,width:2)
            drawText(id<6 ? "FM\(id+1)":id==6 ? "PCM":"PSG\(id-7)",CGPoint(x:6,y:y+3),trackColors[id%8])
            for n in m.notes where n.channel==id {
                var nr=self.rect(n);nr.origin.y += y-laneY(id)
                trackColors[id%8].setFill();ctx.fill(nr.intersection(CGRect(x:left,y:y,width:width,height:h)))
            }
            ctx.restoreGState()
        }
        updatePlayhead()
    }
    @objc private func tapped(_ g:UITapGestureRecognizer){
        guard let m=model else{return};let p=g.location(in:self)
        if p.y<top && p.x>=left {previewPosition=timeAt(p.x);updatePlayhead();m.seek(timeAt(p.x));return}
        if p.x<left && p.y>=top && m.arrangement {
            if let i=laneAt(p.y) {if p.x>=50 {m.solo(min(7,i))}else if p.x>=32 {m.mute(min(7,i))}else{m.chooseHeightTrack(i)}}
            return
        }
        if let n=hit(p) {
            var s=m.multi ? m.selected:Set<Int>()
            if m.multi && s.contains(n.id){s.remove(n.id)}else{s.insert(n.id)}
            m.select(s)
        } else if p.x>=left && p.y>=top {if !m.multi {m.select([])};previewPosition=timeAt(p.x);updatePlayhead();m.seek(timeAt(p.x))}
    }
    @objc private func panned(_ g:UIPanGestureRecognizer) {
        guard let m=model,!pinchActive else{return}
        let p=g.location(in:self)
        switch g.state {
        case .began:
            let start=CGPoint(x:p.x-g.translation(in:self).x,y:p.y-g.translation(in:self).y)
            dragOrigin=start;dragEnd=p;dragIDs=[]
            scrubbing=start.x>=left && (start.y<top || abs(start.x-(left+CGFloat(m.position)*sx-ox))<8)
            if scrubbing {previewPosition=timeAt(p.x);updatePlayhead();return}
            if m.arrangement,start.x<32,start.y>=top,let lane=laneAt(start.y) {reorderFrom=lane;reorderTo=lane;liftOffset=start.y-laneY(lane);liftedY=p.y-liftOffset;UIImpactFeedbackGenerator(style:.medium).impactOccurred();setNeedsDisplay();return}
            if m.tool == .box {panMode = .box}
            else if m.tool != .pan,let n=hit(start) {
                panMode=m.tool
                dragIDs=m.selected.contains(n.id) ? m.selected:[n.id];m.select(dragIDs)
                dragStep=RollMath.pitched(n.channel)
                    ? (m.arrangement ? RollMath.semitoneHeight(pitchRanges[n.channel] ?? 48...72,height:laneSize(n.channel)):sy)
                    : nil
            }else{panMode = .pan}
            g.setTranslation(.zero,in:self)
        case .changed:
            if scrubbing {previewPosition=timeAt(p.x);updatePlayhead();return}
            if reorderFrom != nil {liftedY=p.y-liftOffset;reorderTo=laneAt(p.y) ?? (p.y<top ? m.order.first:m.order.last);setNeedsDisplay();return}
            if panMode == .pan {
                let d=g.translation(in:self);ox-=d.x;oy-=d.y;clamp();updatePlayhead();g.setTranslation(.zero,in:self)
            } else {dragEnd=p}
            setNeedsDisplay()
        case .ended:
            if scrubbing {let t=timeAt(p.x);previewPosition=t;m.seek(t)}
            if let from=reorderFrom,let to=reorderTo {m.reorder(from,to);reorderFrom=nil;reorderTo=nil;liftedY=nil;dragOrigin=nil;dragEnd=nil;setNeedsDisplay();return}
            if !scrubbing,let a=dragOrigin {
                if panMode == .box {
                    let ids=RollMath.box(a,p,rects:notesInView(from:min(a.x,p.x),through:max(a.x,p.x),padding:2).map{($0.id,rect($0))})
                    m.select(m.multi ? m.selected.union(ids):ids)
                } else if panMode == .move || panMode == .resize {
                    let edit=dragEdit(from:a,to:p)
                    m.edit(edit.dt,edit.dp,edit.resize)
                }
            }
            scrubbing=false;dragOrigin=nil;dragEnd=nil;dragIDs=[];setNeedsDisplay()
        case .cancelled,.failed:previewPosition=nil;reorderFrom=nil;reorderTo=nil;scrubbing=false;dragOrigin=nil;dragEnd=nil;dragIDs=[];setNeedsDisplay()
        default:break
        }
    }
    @objc private func pinched(_ g:UIPinchGestureRecognizer){
        guard let m=model else{return}
        let p=g.location(in:self)
        switch g.state {
        case .began:
            pinchActive=true;dragOrigin=nil;dragEnd=nil;dragIDs=[]
            pinchContent=CGPoint(x:(p.x-left+ox)/sx,y:(p.y-top+oy)/sy)
            pinchScale=CGPoint(x:sx,y:sy)
        case .changed:
            sx=min(1600,max(width/CGFloat(m.seconds),pinchScale.x*g.scale))
            sy=min(m.arrangement ? 180:48,max(m.arrangement ? height/CGFloat(m.order.count):2,pinchScale.y*g.scale))
            ox=RollMath.anchoredOffset(point:p.x,origin:left,oldOffset:pinchContent.x*pinchScale.x-(p.x-left),oldScale:pinchScale.x,newScale:sx,extent:contentWidth,viewport:width)
            oy=RollMath.anchoredOffset(point:p.y,origin:top,oldOffset:pinchContent.y*pinchScale.y-(p.y-top),oldScale:pinchScale.y,newScale:sy,extent:contentHeight,viewport:height);updatePlayhead();setNeedsDisplay()
        case .ended,.cancelled,.failed:pinchActive=false
        default:break
        }
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith otherGestureRecognizer:UIGestureRecognizer)->Bool {false}
}

private struct FMInstrumentEditor: View {
    let extracted:[FMInstrument]
    let initial:FMInstrument?
    @Binding var saved:Data
    let apply:(FMInstrument)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var instrument=FMInstrument(name:"Instrument",patch:Array(repeating:0,count:30))
    @State private var library:[FMInstrument]=[]
    @State private var op=0
    private func field(_ title:String,_ index:Int,_ shift:Int,_ mask:Int)->some View {
        Stepper(value:Binding(get:{instrument.value(index,shift,mask)},set:{instrument.set(index,shift,mask,$0)}),in:0...mask){
            HStack{Text(title);Spacer();Text("\(instrument.value(index,shift,mask))").monospacedDigit()}
        }
    }
    private func persist(){if let data=try? JSONEncoder().encode(library){saved=data}}
    var body:some View {
        NavigationStack {
            Form {
                Section("Instrument") {
                    TextField("Name",text:$instrument.name)
                    Menu("Extracted from song") {
                        ForEach(extracted){item in Button(item.name){instrument=item}}
                    }
                    Menu("Saved instruments") {
                        ForEach(library){item in Button(item.name){instrument=item}}
                    }.disabled(library.isEmpty)
                    Button("Save to library") {
                        var item=instrument;item.id=UUID()
                        library.append(item);persist()
                    }.disabled(!instrument.valid || instrument.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    if library.contains(where:{$0.id==instrument.id}) {
                        Button("Delete saved instrument",role:.destructive){library.removeAll{$0.id==instrument.id};persist()}
                    }
                }
                Section("Channel") {
                    field("Algorithm",28,0,7)
                    field("Feedback",28,3,7)
                    field("Amplitude sensitivity",29,4,3)
                    field("Frequency sensitivity",29,0,7)
                }
                Section("Operator") {
                    Picker("Operator",selection:$op){ForEach(0..<4){i in Text("OP \(i+1)").tag(i)}}.pickerStyle(.segmented)
                    let slot=[0,2,1,3][op]
                    field("Detune (register)",slot,4,7)
                    field("Multiplier",slot,0,15)
                    field("Total level (attenuation)",4+slot,0,127)
                    field("Rate scaling",8+slot,6,3)
                    field("Attack rate",8+slot,0,31)
                    field("AM enable",12+slot,7,1)
                    field("Decay rate",12+slot,0,31)
                    field("Sustain rate",16+slot,0,31)
                    field("Sustain level",20+slot,4,15)
                    field("Release rate",20+slot,0,15)
                    field("SSG-EG",24+slot,0,15)
                }
                Section {
                    Text("Apply replaces the patch of selected FM notes. Playback uses the existing edited arrangement engine; original data is unchanged.").font(.caption)
                    Button("Apply to selected notes"){apply(instrument)}.disabled(!instrument.valid)
                }
            }
            .navigationTitle("FM Instrument")
            .toolbar{ToolbarItem(placement:.cancellationAction){Button("Close"){dismiss()}}}
            .onAppear {
                library=(try? JSONDecoder().decode([FMInstrument].self,from:saved))?.filter{$0.valid} ?? []
                if let initial=initial,initial.valid {instrument=initial}
                else if let first=extracted.first {instrument=first}
            }
        }
    }
}
