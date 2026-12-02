import SwiftUI

struct PianoRoll: View {
    @ObservedObject var player: Player
    let score: FMScore
    @State private var notes: [FMNote]
    @State private var channel = 0
    @State private var selected: Int?
    @State private var page = 0
    private let span = 8.0
    init(player: Player, score: FMScore) {
        self.player = player; self.score = score
        _notes = State(initialValue: score.notes)
        _channel = State(initialValue: score.notes.first?.channel ?? 0)
    }
    private var visible: [FMNote] {
        notes.filter { $0.channel == channel && Double($0.start+$0.offset)/44100 < Double(page+1)*span && Double($0.end+$0.offset)/44100 > Double(page)*span }
    }
    private var low: Int {
        max(0,min(96,(visible.map{Int($0.pitch.rounded())+$0.shift}.min() ?? 48)-2))
    }
    private var high: Int {
        min(127,max(low+12,(visible.map{Int($0.pitch.rounded())+$0.shift}.max() ?? 60)+2))
    }
    private var selectedIndex: Int? { notes.firstIndex{$0.id == selected} }
    private func change(pitch: Int = 0, time: Int = 0) {
        guard let i = selectedIndex else { return }
        let n = notes[i]
        let shifted = n.shift+pitch, offset = n.offset+time
        guard n.start+offset >= 0, n.end+offset <= 44100*60, (0...127).contains(Int(n.pitch.rounded())+shifted) else { return }
        notes[i].shift = shifted; notes[i].offset = offset
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Picker("FM channel",selection:$channel) {
                    ForEach(0..<6) { c in Text("FM \(c+1)").tag(c) }
                }.pickerStyle(.segmented).onChange(of:channel) { _,_ in selected = nil }
                HStack {
                    Button { page = max(0,page-1) } label: { Image(systemName:"chevron.left") }.disabled(page==0)
                    Spacer()
                    Text("\(page*8)–\((page+1)*8) seconds").monospacedDigit()
                    Spacer()
                    Button { page += 1 } label: { Image(systemName:"chevron.right") }.disabled(page>=7)
                }
                GeometryReader { geo in
                    let key: CGFloat = 34
                    let width = max(1,geo.size.width-key)
                    let row = max(8,geo.size.height/CGFloat(high-low+1))
                    ZStack(alignment:.topLeading) {
                        Canvas { ctx,size in
                            for p in low...high {
                                let y = CGFloat(high-p)*row
                                let black = [1,3,6,8,10].contains(p%12)
                                ctx.fill(Path(CGRect(x:key,y:y,width:width,height:row)),with:.color(black ? .secondary.opacity(0.12) : .secondary.opacity(0.035)))
                                if p%12==0 { ctx.draw(Text("C\(p/12-1)").font(.system(size:9)),at:CGPoint(x:15,y:y+row/2)) }
                            }
                            for s in 0...8 {
                                let x = key+CGFloat(s)*width/8
                                var line=Path();line.move(to:CGPoint(x:x,y:0));line.addLine(to:CGPoint(x:x,y:size.height))
                                ctx.stroke(line,with:.color(.secondary.opacity(0.35)),lineWidth:1)
                            }
                        }
                        ForEach(visible) { n in
                            let start = max(0,Double(n.start+n.offset)/44100-Double(page)*span)
                            let end = min(span,Double(n.end+n.offset)/44100-Double(page)*span)
                            let y = CGFloat(high-Int(n.pitch.rounded())-n.shift)*row
                            Button { selected=n.id } label: {
                                RoundedRectangle(cornerRadius:3).fill(selected==n.id ? Color.orange : Color.accentColor)
                            }.buttonStyle(.plain)
                            .frame(width:max(5,CGFloat(end-start)/8*width),height:max(5,row-1))
                            .offset(x:key+CGFloat(start)/8*width,y:y)
                            .accessibilityLabel("Note \(Int(n.pitch.rounded())+n.shift), \(start) seconds")
                        }
                    }.clipped()
                }.frame(height:320).background(.thinMaterial,in:RoundedRectangle(cornerRadius:10))
                if let i = selectedIndex {
                    Text("MIDI note \(Int(notes[i].pitch.rounded())+notes[i].shift) · \(Double(notes[i].start+notes[i].offset)/44100, specifier:"%.3f") s")
                    HStack {
                        Button("− Semitone") { change(pitch:-1) }
                        Button("+ Semitone") { change(pitch:1) }
                    }.buttonStyle(.bordered)
                    HStack {
                        Button("← 50 ms") { change(time:-2205) }
                        Button("50 ms →") { change(time:2205) }
                    }.buttonStyle(.bordered)
                    Button("Reset selected note") { notes[i].shift=0; notes[i].offset=0 }
                } else { Text("Tap a note to edit its pitch or timing.").foregroundStyle(.secondary) }
                Button { Task { await player.audition(channel:channel,notes:notes) } } label: {
                    Label("Play edited FM channel",systemImage:"play.fill").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).disabled(player.busy || !notes.contains{$0.channel==channel})
                HStack {
                    Button("Pause / resume") { player.toggle() }
                    Button("Stop") { player.stop() }
                    Button("Original") { player.restoreOriginal() }
                }.buttonStyle(.bordered).disabled(player.busy)
                if player.busy { ProgressView("Rendering…") }
                if let error=player.error { Text(error).foregroundStyle(.red) }
                if player.editedPreview, let url=player.output { ShareLink(item:url) { Label("Export edited solo WAV",systemImage:"square.and.arrow.up") } }
                Button("Reset all edits") { notes=score.notes; selected=nil }
                Text("Experimental FM solo editor. Note-start patches only; pitch automation, PSG, DAC and SPC editing are not included. Original playback remains available.").font(.caption).foregroundStyle(.secondary)
            }.padding()
        }.navigationTitle("Piano roll")
    }
}
