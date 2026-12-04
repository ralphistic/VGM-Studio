import Foundation

enum StudioTimeline {
    static let sampleRate = 44_100
    static let maxFrames = sampleRate * 60 * 20
    static func editedLength(original: Int, notes: [FMNote]) -> Int {
        min(maxFrames, max(original, notes.map { $0.end + $0.offset + $0.resize }.max() ?? 0))
    }
}

// Editable Genesis VGM events; music outside this command subset remains playback-only.
struct FMNote: Identifiable, Codable, Equatable {
    let id: Int
    let channel: Int
    let start: Int
    let end: Int
    let pitch: Double
    var patch: [Int]
    var shift = 0
    var offset = 0
    var resize = 0
}
struct FMScore {
    let notes: [FMNote]
    let clock: Int
    let duration: Int
    var psgClock: Int = 3579545
    static func parse(_ data: Data) throws -> FMScore {
        let b = [UInt8](data)
        func fail(_ s: String) -> PlaybackError { PlaybackError(message: s) }
        guard b.count >= 64, Array(b.prefix(4)) == [86,103,109,32] else { throw fail("Editor currently supports uncompressed Genesis VGM") }
        func u32(_ p: Int) -> Int { (0..<4).reduce(0) { $0 | Int(b[p+$1]) << ($1*8) } }
        let end = u32(4)+4, clock = u32(44)
        guard end <= b.count, end >= 64, clock > 0, clock < 20_000_000 else { throw fail("Unsupported VGM header or FM clock") }
        var p = u32(8) >= 0x150 && u32(52) != 0 ? 52+u32(52) : 64
        guard p >= 64, p < end else { throw fail("Invalid VGM offset") }
        var t = 0, high = 0
        var regs = Array(repeating: Array(repeating: 0, count: 256), count: 2)
        var freq = Array(repeating: 0, count: 6)
        var active = [Int: FMNote]()
        var notes = [FMNote]()
        func take() throws -> Int { guard p < end else { throw fail("Truncated VGM") }; defer { p += 1 }; return Int(b[p]) }
        func finish(_ c: Int) {
            if let n = active.removeValue(forKey: c), t > n.start {
                notes.append(FMNote(id:n.id,channel:c,start:n.start,end:t,pitch:n.pitch,patch:n.patch))
            }
        }
        var nextID = 0
        let psgClock = u32(12) & 0x3fffffff
        var psgLatch=0, periods=[0,0,0,0], volumes=[15,15,15,15]
        var pcmStart:Int?, pcmWrites=[Int](), pcmBank=[UInt8](), pcmPosition=0
        func dac(_ value:Int) {
            if let start=pcmStart {pcmWrites += [t-start,value]}
        }
        func closePCM() {
            if let start=pcmStart,t>start,!pcmWrites.isEmpty {
                notes.append(FMNote(id:nextID,channel:6,start:start,end:t,pitch:60,patch:pcmWrites));nextID+=1
            }
            pcmStart=nil;pcmWrites=[]
        }
        func psg(_ value:Int) {
            if value&128 != 0 {psgLatch=(value>>4)&7}
            let c=psgLatch/2
            let oldPeriod=periods[c],oldVolume=volumes[c]
            if psgLatch&1 != 0 {volumes[c]=value&15}
            else if c==3 {periods[c]=value&7}
            else if value&128 != 0 {periods[c]=(periods[c]&0x3f0)|(value&15)}
            else {periods[c]=(periods[c]&15)|((value&63)<<4)}
            if periods[c] != oldPeriod || volumes[c] != oldVolume {
                // Period changes are treated as new editable note segments; envelope steps retain their volume.
                finish(8+c)
                if volumes[c]<15 && (c==3 || periods[c]>0) {
                    let pitch=c==3 ? 60 : 69+12*log2(Double(max(1,psgClock))/(32*Double(periods[c])*440))
                    active[8+c]=FMNote(id:nextID,channel:8+c,start:t,end:t,pitch:pitch,patch:[periods[c],volumes[c]]);nextID+=1
                }
            }
        }
        func finishAll()->FMScore {
            for c in 0..<12 {finish(c)}
            closePCM()
            return FMScore(notes:notes.sorted{$0.start == $1.start ? $0.id<$1.id:$0.start<$1.start},clock:clock,duration:t,psgClock:max(1,psgClock))
        }
        while p < end && t < StudioTimeline.maxFrames {
            let op = try take()
            switch op {
            case 0x66:
                return finishAll()
            case 0x52,0x53:
                let port = op-0x52, r = try take(), x = try take()
                regs[port][r] = x
                if (0xa4...0xa6).contains(r) { high = x & 63 }
                if (0xa0...0xa2).contains(r) { freq[port*3+r-0xa0] = (high << 8)|x }
                if port==0 && r==0x2b {
                    if x&128 != 0 {finish(5);if pcmStart==nil {pcmStart=t}}
                    else {closePCM()}
                }
                if port==0 && r==0x2a {dac(x)}
                if port == 0 && r == 0x28 {
                    let raw = x & 7
                    if raw == 3 || raw == 7 { continue }
                    let c = (raw/4)*3+raw%4
                    if x & 240 == 0 { finish(c); continue }
                    if active[c] != nil || (c == 5 && regs[0][0x2b] & 128 != 0) { continue }
                    let f = freq[c], hz = Double(f & 2047)*pow(2,Double((f>>11)-1))*Double(clock)/(144*1048576)
                    if hz <= 0 { continue }
                    let bank = c/3, ch = c%3
                    var patch = [Int]()
                    for base in stride(from:0x30,through:0x90,by:16) {
                        for slot in [0,4,8,12] { patch.append(regs[bank][base+slot+ch]) }
                    }
                    patch += [regs[bank][0xb0+ch],regs[bank][0xb4+ch]]
                    active[c] = FMNote(id:nextID,channel:c,start:t,end:t,pitch:69+12*log2(hz/440),patch:patch)
                    nextID += 1
                }
            case 0x50: psg(try take())
            case 0x4f: _ = try take()
            case 0x61: let lo = try take(); t += lo | (try take()<<8)
            case 0x62: t += 735
            case 0x63: t += 882
            case 0x70...0x7f: t += op-0x6f
            case 0x80...0x8f:
                if pcmPosition<pcmBank.count {dac(Int(pcmBank[pcmPosition]));pcmPosition+=1}
                t += op&15
            case 0xe0:
                guard p+4<=end else {throw fail("Truncated PCM seek")}
                pcmPosition=u32(p);p+=4
            case 0x67:
                guard try take() == 0x66 else { throw fail("Invalid data block") }
                let type = try take()
                guard p+4 <= end else { throw fail("Truncated block") }
                let n = u32(p); p += 4
                guard n <= end-p else { throw fail("Truncated block") }; if type==0 {pcmBank.append(contentsOf:b[p..<p+n])};p += n
            default: throw fail(String(format:"Unsupported editor command %02X",op))
            }
        }
        guard t <= StudioTimeline.maxFrames, p == end || (p < end && b[p] == 0x66) else {
            throw fail("Arrangement exceeds the 20-minute editor limit")
        }
        return finishAll()
    }
    struct PitchPoint {
        let tick: Int
        let pitch: Double
    }

    private func fmFrequency(_ pitch: Double) throws -> (high: Int, low: Int) {
        guard pitch.isFinite, (-24.0...160.0).contains(pitch) else { throw PlaybackError(message: "Pitch outside FM range") }
        let hz = 440 * pow(2, (pitch - 69) / 12)
        var best = (Double.infinity, 0, 0)
        for block in 0..<8 {
            let f = Int((hz * 144 * 1048576 / (Double(clock) * pow(2, Double(block-1)))).rounded())
            if (1...2047).contains(f) {
                let err = abs(Double(f) * Double(clock) * pow(2, Double(block-1)) / (144 * 1048576) - hz)
                if err < best.0 { best = (err, block, f) }
            }
        }
        guard best.0.isFinite else { throw PlaybackError(message: "Pitch outside FM range") }
        return ((best.1 << 3) | (best.2 >> 8), best.2 & 255)
    }

    func audition(channel: Int, edited: [FMNote], bends: [Int:[PitchPoint]] = [:]) throws -> Data {
        // Rebuild one FM voice, optionally with a supplied chip-clock pitch curve.
        var events = [(Int,Int,Int)]()
        var lastEnd = 0
        let selected = edited.filter{$0.channel == channel}.sorted {
            let a = $0.start+$0.offset, b = $1.start+$1.offset
            return a == b ? $0.id < $1.id : a < b
        }
        for (index,n) in selected.enumerated() {
            let start = max(0,n.start+n.offset)
            let next = index+1 < selected.count ? max(0,selected[index+1].start+selected[index+1].offset) : StudioTimeline.maxFrames
            let end = min(next, min(StudioTimeline.maxFrames,max(start+1,n.end+n.offset+n.resize)))
            // Last onset wins, including simultaneous onsets. Never mutate edited data.
            guard end > start else { continue }
            lastEnd = end
            let first = try fmFrequency(n.pitch + Double(n.shift))
            var i = 0
            for base in stride(from:0x30,through:0x90,by:16) {
                for slot in [0,4,8,12] { events.append((start,base+slot,n.patch[i])); i += 1 }
            }
            events += [(start,0xb0,n.patch[28]),(start,0xb4,n.patch[29]|192),(start,0xa4,first.high),(start,0xa0,first.low),(start,0x28,240)]
            var last = first
            for point in bends[n.id] ?? [] where point.tick > start && point.tick < end {
                let frequency = try fmFrequency(point.pitch + Double(n.shift))
                if frequency != last {
                    events.append((point.tick,0xa4,frequency.high))
                    events.append((point.tick,0xa0,frequency.low))
                    last = frequency
                }
            }
            events.append((end,0x28,0))
        }
        var bytes = [UInt8](repeating:0,count:64)
        func put(_ p:Int,_ v:Int) { for i in 0..<4 { bytes[p+i] = UInt8(truncatingIfNeeded:v>>(i*8)) } }
        bytes.replaceSubrange(0..<4,with:[86,103,109,32]); put(8,0x150); put(44,clock); put(52,12)
        var t = 0
        func wait(_ until:Int) { while t < until { let n = min(65535,until-t); bytes += [0x61,UInt8(n&255),UInt8(n>>8)]; t += n } }
        for (tick,r,v) in events { wait(tick); bytes += [0x52,UInt8(r),UInt8(v)] }
        wait(min(StudioTimeline.maxFrames,max(lastEnd+4410,duration))); bytes.append(0x66)
        put(24,t); put(4,bytes.count-4)
        return Data(bytes)
    }
}


extension FMScore {
    // Preserve original commands for every unedited channel, including PSG and DAC.
    // Replace only FM channel-local commands for channels whose notes changed.
    func arrangement(source: Data, edited: [FMNote]) throws -> Data {
        let changed = Set((0..<12).filter { c in
            notes.filter{$0.channel == c} != edited.filter{$0.channel == c}
        })
        if changed.isEmpty { return source }
        let b = [UInt8](source)
        func u32(_ a:[UInt8],_ p:Int)->Int { (0..<4).reduce(0){$0 | Int(a[p+$1])<<($1*8)} }
        guard b.count>=64 else { throw PlaybackError(message:"Invalid source") }
        let end=u32(b,4)+4
        var p = u32(b,8)>=0x150 && u32(b,52) != 0 ? 52+u32(b,52) : 64
        guard p>=64,p<end,end<=b.count else { throw PlaybackError(message:"Invalid VGM bounds") }
        var out=Array(b.prefix(p))
        var replacements=[(Int,[UInt8])]()
        for c in changed.sorted() where c<6 {
            let a=[UInt8](try audition(channel:c,edited:edited))
            var i=64,t=0
            let bank=c/3, ch=c%3, key=(bank*4)+ch
            while i<a.count {
                let op=a[i];i+=1
                if op==0x66 {break}
                if op==0x61 { t+=Int(a[i]) | Int(a[i+1])<<8;i+=2;continue }
                guard op==0x52,i+1<a.count else {throw PlaybackError(message:"Internal FM event error")}
                let reg=a[i], value=a[i+1];i+=2
                if reg==0x28 { replacements.append((t,[0x52,reg,value|UInt8(key)])) }
                else { replacements.append((t,[UInt8(0x52+bank),reg+UInt8(ch),value])) }
            }
        }
        if changed.contains(6) {
            let clips=edited.filter{$0.channel==6}.sorted{$0.start+$0.offset<$1.start+$1.offset}
            for (i,n) in clips.enumerated() {
                let start=max(0,n.start+n.offset)
                let natural=max(1,n.end-n.start+n.resize)
                let end=min(StudioTimeline.maxFrames,min(start+natural,i+1<clips.count ? clips[i+1].start+clips[i+1].offset:StudioTimeline.maxFrames))
                guard end>start else {continue}
                replacements.append((start,[0x52,0x2b,128]))
                let ratio=Double(natural)/Double(max(1,n.end-n.start))
                for j in stride(from:0,to:n.patch.count-1,by:2) {
                    let t=start+Int(Double(n.patch[j])*ratio)
                    if t<end {replacements.append((t,[0x52,0x2a,UInt8(n.patch[j+1])]))}
                }
                replacements.append((end,[0x52,0x2a,128,0x52,0x2b,0]))
            }
        }
        for c in changed.sorted() where c>=8 {
            let ch=c-8
            let ns=edited.filter{$0.channel==c}.sorted{$0.start+$0.offset<$1.start+$1.offset}
            for (i,n) in ns.enumerated() {
                let start=max(0,n.start+n.offset)
                let end=min(StudioTimeline.maxFrames,min(max(start+1,n.end+n.offset+n.resize),i+1<ns.count ? ns[i+1].start+ns[i+1].offset:StudioTimeline.maxFrames))
                guard end>start,n.patch.count>=2 else{continue}
                let period=ch==3 ? n.patch[0]:min(1023,max(1,Int((Double(n.patch[0])*pow(2,-Double(n.shift)/12)).rounded())))
                let latch=0x80|(ch<<5)
                var cmd:[UInt8]=[0x50,UInt8(latch|(period&15))]
                if ch<3 {cmd += [0x50,UInt8(period>>4)]}
                cmd += [0x50,UInt8(latch|16|n.patch[1])]
                replacements.append((start,cmd))
                replacements.append((end,[0x50,UInt8(latch|31)]))
            }
        }
        // Swift sort is stable; preserve each chip register write's original order.
        replacements.sort{$0.0<$1.0}
        var time=0, written=0, k=0, latch:UInt8=0
        var psgLatch:UInt8=0
        var originalPeriods=[0,0,0,0]
        var originalVolumes=[15,15,15,15]
        func wait(_ tick:Int) {
            while written<tick {let n=min(65535,tick-written);out += [0x61,UInt8(n&255),UInt8(n>>8)];written+=n}
        }
        func flush(_ tick:Int) {
            while k<replacements.count && replacements[k].0<=tick {
                wait(replacements[k].0);out += replacements[k].1;k+=1
            }
            wait(tick)
        }
        func take(_ n:Int)throws->[UInt8] {
            guard n>=0,n<=end-p else {throw PlaybackError(message:"Truncated VGM arrangement")}
            defer{p+=n};return Array(b[p..<p+n])
        }
        let limit=StudioTimeline.maxFrames
        while p<end && time<limit {
            let op=try take(1)[0]
            if op==0x66 {break}
            switch op {
            case 0x61:let x=try take(2);time+=Int(x[0]) | Int(x[1])<<8
            case 0x62:time+=735
            case 0x63:time+=882
            case 0x70...0x7f:time+=Int(op&15)+1
            case 0x80...0x8f:flush(time);if !changed.contains(6){out.append(0x80)};time+=Int(op&15)
            case 0x50:
                let x=try take(1)[0];flush(time)
                if x&128 != 0 {psgLatch=(x>>4)&7}
                let c=Int(psgLatch/2),base=0x80|Int(psgLatch)<<4
                if psgLatch&1 != 0 {originalVolumes[c]=Int(x&15)}
                else if c==3 {originalPeriods[c]=Int(x&7)}
                else if x&128 != 0 {originalPeriods[c]=(originalPeriods[c]&0x3f0)|Int(x&15)}
                else {originalPeriods[c]=(originalPeriods[c]&15)|(Int(x&63)<<4)}
                if !changed.contains(8+c) {
                    // Reassert latch after injected PSG writes, preserving unrelated channel state.
                    if x&128 != 0 {out += [0x50,x]}
                    else {
                        let low=psgLatch&1 != 0 ? originalVolumes[c]:originalPeriods[c]&15
                        out += [0x50,UInt8(base|low),0x50,x]
                    }
                }
            case 0x4f:let x=try take(1);flush(time);out += [op]+x
            case 0xe0:let x=try take(4);flush(time);out += [op]+x
            case 0x67:
                let h=try take(6);guard h[0]==0x66 else {throw PlaybackError(message:"Invalid block")}
                let x=try take(u32(h,2));flush(time);out += [op]+h+x
            case 0x52,0x53:
                let x=try take(2), r=Int(x[0]), port=Int(op-0x52), c=port*3+(r&3)
                flush(time)
                if port==0 && (r==0x2a || r==0x2b) && changed.contains(6) {continue}
                if (0xa4...0xa6).contains(r) { latch=x[1] }
                if port==0 && r==0x28 {
                    let raw=Int(x[1]&7)
                    if raw==3 || raw==7 || !changed.contains((raw/4)*3+raw%4) {out += [op]+x}
                } else if (0xa0...0xa2).contains(r) {
                    if !changed.contains(c) {out += [op,UInt8(r+4),latch,op]+x}
                } else if ((0x30...0x9e).contains(r) || (0xb0...0xb6).contains(r)) && r&3<3 {
                    if !changed.contains(c) {out += [op]+x}
                } else {out += [op]+x}
            default:throw PlaybackError(message:String(format:"Unsupported arrangement command %02X",op))
            }
        }
        let finish=min(limit,max(time,replacements.last?.0 ?? 0))
        flush(finish);out.append(0x66)
        func put(_ p:Int,_ v:Int){for i in 0..<4 {out[p+i]=UInt8(truncatingIfNeeded:v>>(8*i))}}
        put(4,out.count-4);put(20,0);put(24,finish);put(28,0);put(32,0)
        return Data(out)
    }
}

struct FMInstrument: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var patch: [Int]
    var valid: Bool { patch.count == 30 && patch.allSatisfy{(0...255).contains($0)} }
    static func extract(_ notes:[FMNote])->[FMInstrument] {
        var seen=Set<[Int]>()
        var result=[FMInstrument]()
        for n in notes where (0..<6).contains(n.channel) && n.patch.count==30 {
            if seen.insert(n.patch).inserted {
                result.append(FMInstrument(name:"FM \(n.channel+1) · Patch \(result.count+1)",patch:n.patch))
            }
        }
        return result
    }
    func applying(to notes:[FMNote],ids:Set<Int>)->[FMNote] {
        guard valid else{return notes}
        return notes.map { n in
            guard ids.contains(n.id),(0..<6).contains(n.channel) else{return n}
            var edited=n;edited.patch=patch;return edited
        }
    }
    func value(_ index:Int,_ shift:Int,_ mask:Int)->Int {
        guard valid,(0..<30).contains(index) else{return 0}
        return (patch[index]>>shift)&mask
    }
    mutating func set(_ index:Int,_ shift:Int,_ mask:Int,_ value:Int) {
        guard valid,(0..<30).contains(index) else{return}
        patch[index]=(patch[index]&(~(mask<<shift)))|((value&mask)<<shift)
    }
}
