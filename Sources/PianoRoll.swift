import SwiftUI

struct PianoRoll: View {
    @ObservedObject var player: Player
    let score: FMScore
    @State private var channel = 0
    @State private var selected = Set<Int>()
    @State private var multi = false
    @State private var resizeMode = false
    @State private var zoom = 1.0
    @State private var pitchZoom = 1.0
    @State private var undoStack: [[FMNote]] = []
    @State private var redoStack: [[FMNote]] = []
    @State private var dragBase: [FMNote]?
    @State private var dragIDs = Set<Int>()
    @State private var dragNote: Int?
    @State private var cursor = 0.0
    @State private var rendered = false
    @State private var errorMessage: String?
    private var notes: [FMNote] { player.editedNotes }
    private var channelNotes: [FMNote] { notes.filter { $0.channel == channel } }
    private var seconds: Double { max(1,Double(score.duration)/44100) }
    private var scale: CGFloat { CGFloat(80*zoom) }
    private var rowHeight: CGFloat { CGFloat(18*pitchZoom) }
    private var rollWidth: CGFloat { CGFloat(seconds)*scale }
    private var rollHeight: CGFloat { 128*rowHeight }
    private func record(_ old: [FMNote]) {
        undoStack.append(old)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
        rendered = false
    }
    private func stopForEdit() {
        if player.playing { cursor = player.position; player.toggle() }
        rendered = false
    }
    private func apply(_ base: [FMNote], ids: Set<Int>, dt: Int, dp: Int, length: Int = 0) {
        let chosen = base.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let minTime = chosen.map{$0.start+$0.offset}.min() ?? 0
        let maxTime = chosen.map{$0.end+$0.offset+$0.resize}.max() ?? 0
        let minPitch = chosen.map{Int($0.pitch.rounded())+$0.shift}.min() ?? 0
        let maxPitch = chosen.map{Int($0.pitch.rounded())+$0.shift}.max() ?? 127
        let time = min(max(dt,-minTime),max(0,44100*60-maxTime))
        let pitch = min(max(dp,-minPitch),127-maxPitch)
        player.editedNotes = base.map { n in
            guard ids.contains(n.id) else { return n }
            var x = n
            x.offset += time; x.shift += pitch
            let start = x.start+x.offset
            x.resize = min(44100*60-x.end-x.offset,max(start+1-x.end-x.offset,x.resize+length))
            return x
        }
    }
    private func edit(dt: Int = 0, dp: Int = 0, length: Int = 0) {
        guard !selected.isEmpty else { return }
        let old = notes; stopForEdit(); record(old)
        apply(old,ids:selected,dt:dt,dp:dp,length:length)
    }
    private func choose(_ id: Int) {
        if multi {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        } else { selected = [id] }
    }
    private func scrub(_ x: CGFloat) {
        cursor = min(seconds,max(0,Double(x/scale)))
        if rendered { player.seek(cursor) }
    }
    private func undo() {
        guard let old = undoStack.popLast() else { return }
        stopForEdit(); redoStack.append(notes); player.editedNotes = old
        selected = selected.intersection(Set(old.map{$0.id}))
    }
    private func redo() {
        guard let next = redoStack.popLast() else { return }
        stopForEdit(); undoStack.append(notes); player.editedNotes = next
        selected = selected.intersection(Set(next.map{$0.id}))
    }
    private var ruler: some View {
        Canvas { ctx,size in
            let step = zoom < 0.8 ? 5 : zoom < 2 ? 1 : 0.5
            for t in stride(from:0.0,through:seconds,by:step) {
                let x = CGFloat(t)*scale
                ctx.draw(Text(String(format:step < 1 ? "%.1f" : "%.0f",t)).font(.system(size:10)),at:CGPoint(x:x+13,y:12))
            }
        }.frame(width:rollWidth,height:28)
        .background(.regularMaterial)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local).onChanged { scrub($0.location.x) })
    }
    private var grid: some View {
        Canvas { ctx,size in
            for p in 0..<128 {
                let y = CGFloat(127-p)*rowHeight
                let dark = [1,3,6,8,10].contains(p%12)
                ctx.fill(Path(CGRect(x:0,y:y,width:size.width,height:rowHeight-0.5)),with:.color(.secondary.opacity(dark ? 0.14 : 0.04)))
                if p%12==0 {
                    ctx.draw(Text("C\(p/12-1)").font(.system(size:10)),at:CGPoint(x:14,y:y+rowHeight/2))
                }
            }
            for t in stride(from:0.0,through:seconds,by:1.0) {
                let x = CGFloat(t)*scale
                var line=Path();line.move(to:CGPoint(x:x,y:0));line.addLine(to:CGPoint(x:x,y:size.height))
                ctx.stroke(line,with:.color(.secondary.opacity(0.35)),lineWidth:1)
            }
        }.frame(width:rollWidth,height:rollHeight)
        .contentShape(Rectangle()).onTapGesture { if !multi { selected.removeAll() } }
    }
    private func noteView(_ n: FMNote) -> some View {
        let x = CGFloat(n.start+n.offset)/44100*scale
        let y = CGFloat(127-Int(n.pitch.rounded())-n.shift)*rowHeight
        let w = max(6,CGFloat(n.end-n.start+n.resize)/44100*scale)
        return RoundedRectangle(cornerRadius:3)
            .fill(selected.contains(n.id) ? Color.orange : Color.accentColor)
            .overlay(alignment:.trailing) {
                if resizeMode { Rectangle().fill(.white.opacity(0.65)).frame(width:3).padding(.vertical,2) }
            }
            .frame(width:w,height:max(6,rowHeight-2))
            .contentShape(Rectangle())
            .onTapGesture { choose(n.id) }
            .highPriorityGesture(DragGesture(minimumDistance:4,coordinateSpace:.named("roll")).onChanged { v in
                if dragBase == nil {
                    stopForEdit()
                    if !selected.contains(n.id) { selected = [n.id] }
                    dragBase = notes; dragIDs = selected; dragNote = n.id
                }
                guard let base = dragBase, dragNote == n.id else { return }
                let dt = Int((Double(v.translation.width/scale)*44100/441).rounded())*441
                let dp = Int((-v.translation.height/rowHeight).rounded())
                apply(base,ids:dragIDs,dt:resizeMode ? 0 : dt,dp:resizeMode ? 0 : dp,length:resizeMode ? dt : 0)
            }.onEnded { _ in
                if let base = dragBase, dragNote == n.id { record(base) }
                dragBase=nil; dragNote=nil; dragIDs=[]
            })
            .offset(x:x,y:y)
    }
    private var roll: some View {
        ScrollViewReader { proxy in
            ScrollView([.horizontal,.vertical]) {
                VStack(spacing:0) {
                    ruler
                    ZStack(alignment:.topLeading) {
                        grid
                        ForEach(channelNotes) { n in noteView(n) }
                        Rectangle().fill(Color.red).frame(width:2,height:rollHeight)
                            .offset(x:CGFloat(cursor)*scale).allowsHitTesting(false)
                        ForEach(0..<128) { p in
                            Color.clear.frame(width:1,height:1).offset(y:CGFloat(127-p)*rowHeight).id("pitch\(p)").allowsHitTesting(false)
                        }
                    }.frame(width:rollWidth,height:rollHeight,alignment:.topLeading)
                    .coordinateSpace(name:"roll")
                }
            }.frame(height:340)
            .background(.thinMaterial,in:RoundedRectangle(cornerRadius:8))
            .onAppear {
                let p = channelNotes.first.map{Int($0.pitch.rounded())+$0.shift} ?? 60
                proxy.scrollTo("pitch\(p)",anchor:.center)
            }
            .onChange(of:channel) { _,_ in
                let p = channelNotes.first.map{Int($0.pitch.rounded())+$0.shift} ?? 60
                proxy.scrollTo("pitch\(p)",anchor:.center)
            }
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                // Relative magnification from a stable baseline is handled below.
                if pinchStart == nil { pinchStart = zoom }
                zoom = min(8,max(0.25,(pinchStart ?? 1)*Double(value.magnification)))
            }.onEnded { _ in pinchStart=nil })
        }
    }
    @State private var pinchStart: Double?
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                Picker("FM channel",selection:$channel) {
                    ForEach(0..<6) { c in Text("FM \(c+1)").tag(c) }
                }.pickerStyle(.segmented).onChange(of:channel) { _,_ in stopForEdit(); selected.removeAll() }
                HStack {
                    Button { undo() } label: { Image(systemName:"arrow.uturn.backward") }.disabled(undoStack.isEmpty)
                    Button { redo() } label: { Image(systemName:"arrow.uturn.forward") }.disabled(redoStack.isEmpty)
                    Spacer()
                    Toggle("Multi",isOn:$multi).toggleStyle(.button)
                    Button("All") { selected=Set(channelNotes.map{$0.id}) }
                    Button("None") { selected.removeAll() }
                }.buttonStyle(.bordered)
                HStack {
                    Text("Time zoom").font(.caption)
                    Slider(value:$zoom,in:0.25...8)
                    Text("Pitch").font(.caption)
                    Slider(value:$pitchZoom,in:0.65...2)
                }
                roll
                HStack {
                    Text(String(format:"%.2f s",cursor)).monospacedDigit()
                    Slider(value:Binding(get:{cursor},set:{cursor=$0;if rendered {player.seek($0)}}),in:0...seconds)
                }
                HStack {
                    Toggle("Resize",isOn:$resizeMode).toggleStyle(.button)
                    Spacer()
                    Text("\(selected.count) selected").font(.caption)
                    Button("Delete",role:.destructive) {
                        stopForEdit(); record(notes); player.editedNotes.removeAll{selected.contains($0.id)}; selected.removeAll()
                    }.disabled(selected.isEmpty)
                }
                HStack {
                    Button("− semitone") { edit(dp:-1) }
                    Button("+ semitone") { edit(dp:1) }
                    Button("← 50 ms") { edit(dt:-2205) }
                    Button("50 ms →") { edit(dt:2205) }
                }.buttonStyle(.bordered).font(.caption).disabled(selected.isEmpty)
                Button {
                    if rendered { player.toggle() }
                    else {
                        errorMessage=nil
                        Task {
                            await player.audition(channel:channel,notes:notes,from:cursor)
                            rendered = player.error == nil && player.editedPreview
                            errorMessage = player.error
                        }
                    }
                } label: {
                    Label(player.playing && rendered ? "Pause" : "Play edited FM channel",systemImage:player.playing && rendered ? "pause.fill":"play.fill").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).disabled(player.busy || channelNotes.isEmpty)
                HStack {
                    Button("Stop") { player.stop(); cursor=0 }
                    Button("Original") { player.restoreOriginal(); rendered=false;cursor=0 }
                    Button("Reset edits") { stopForEdit();record(notes);player.editedNotes=score.notes;selected.removeAll() }
                }.buttonStyle(.bordered).disabled(player.busy)
                if player.busy { ProgressView("Rendering…") }
                if let e = errorMessage ?? player.error { Text(e).foregroundStyle(.red).textSelection(.enabled) }
                if rendered, let url=player.output { ShareLink(item:url) { Label("Export edited solo WAV",systemImage:"square.and.arrow.up") } }
                Text("Drag notes to move; enable Resize to change length. Drag ruler to seek. Pinch to zoom time. FM solo preview; overlapping notes use latest onset. Edits retained while this source is loaded.").font(.caption).foregroundStyle(.secondary)
            }.padding()
        }.navigationTitle("Piano roll")
        .onAppear { channel=notes.first?.channel ?? 0 }
        .onChange(of:player.position) { _,value in if rendered && player.playing { cursor=value } }
    }
}
