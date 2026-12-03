import Foundation
struct PlaybackError: LocalizedError { let message: String; var errorDescription: String? { message } }
func require(_ condition: Bool, _ message: String) { if !condition { fatalError(message) } }
func fixture() -> Data {
    var b = [UInt8](repeating:0,count:64)
    func put(_ p:Int,_ v:Int) { for i in 0..<4 { b[p+i]=UInt8(truncatingIfNeeded:v>>(8*i)) } }
    b.replaceSubrange(0..<4,with:[86,103,109,32]);put(8,0x150);put(44,7670453);put(52,12)
    func wr(_ r:Int,_ v:Int) { b += [0x52,UInt8(r),UInt8(v)] }
    for o in [0,4,8,12] { wr(0x30+o,1);wr(0x40+o,o == 12 ? 0 : 127);wr(0x50+o,31);wr(0x80+o,15) }
    wr(0xb0,7);wr(0xb4,192);wr(0xa4,0x22);wr(0xa0,0x84)
    b += [0x61,0x44,0xac] // 44100 samples silence
    wr(0x28,240);b += [0x61,0x22,0x56];wr(0x28,240)
    b += [0x61,0x22,0x56];wr(0x28,0);b += [0x61,0x44,0xac,0x66]
    put(24,132300);put(4,b.count-4);return Data(b)
}
func audio(_ data:Data) throws -> [Int16] {
    var emu: OpaquePointer?
    let err = data.withUnsafeBytes { gme_open_data($0.baseAddress,$0.count,&emu,44100) }
    require(err == nil,"GME open failed")
    guard let emu else { fatalError("no emulator") }; defer { gme_delete(emu) }
    gme_ignore_silence(emu, 1) // Preserve source timeline for note editing.
    require(gme_start_track(emu,0)==nil,"GME start failed")
    var pcm=[Int16](repeating:0,count:44100*4*2)
    let status=pcm.withUnsafeMutableBufferPointer { gme_play(emu,Int32($0.count),$0.baseAddress) }
    require(status==nil,"GME render failed");return pcm
}
func hz(_ pcm:[Int16], start:Int, end:Int) -> Double {
    var crossings=0
    for i in (start+1)..<end { if pcm[2*(i-1)] <= 0 && pcm[2*i] > 0 { crossings += 1 } }
    return Double(crossings)*44100/Double(end-start)
}
func rms(_ pcm:[Int16],_ a:Int,_ b:Int)->Double {
    sqrt((a..<b).reduce(0.0){$0+pow(Double(pcm[$1*2]),2)}/Double(b-a))
}
let input=fixture()
let score=try FMScore.parse(input)
require(score.notes.count==1,"Repeated key-on split note")
let n=score.notes[0]
require(n.start==44100 && n.end==88200 && n.channel==0,"Incorrect note boundaries")
require(n.patch.count==30 && n.patch[28]==7,"Patch extraction incorrect")
let original=try audio(score.audition(channel:0,edited:score.notes))
var edited=score.notes;edited[0].shift=12;edited[0].offset=4410
let generated=try score.audition(channel:0,edited:edited)
let reparsed=try FMScore.parse(generated)
require(reparsed.notes[0].start==48510 && reparsed.notes[0].end==92610,"Edited timing not encoded")
require(abs(reparsed.notes[0].pitch-n.pitch-12)<0.05,"Edited pitch not encoded")
let changed=try audio(generated)
let a=hz(original,start:55000,end:80000), b=hz(changed,start:55000,end:80000)
print("Measured frequencies: \(a), \(b)")
require(a>100 && abs(b/a-2)<0.04,"Rendered pitch did not double: original=\(a), edited=\(b), expected initial MIDI=\(n.pitch)")
require(rms(original,45000,47000)>20 && rms(changed,45000,47000)<5,"Rendered note onset did not move")
require(score.notes[0].shift==0 && score.notes[0].offset==0,"Original mutated")
print("PASS: boundaries, patch, edited register timing/pitch, audible octave, delayed onset, source preservation")

var overlap = score.notes
var second = FMNote(id:99,channel:0,start:80000,end:110000,pitch:n.pitch+7,patch:n.patch)
overlap.append(second)
let overlapData = try score.audition(channel:0,edited:overlap)
let resolved = try FMScore.parse(overlapData)
require(resolved.notes.count==2 && resolved.notes[0].end==80000 && resolved.notes[1].start==80000,"Overlap policy failed")
let overlapPCM = try audio(overlapData)
require(rms(overlapPCM,90000,100000)>20,"Overlap render silent")
require(overlap[0].end==88200,"Overlap changed editable data")
print("PASS: overlapping notes render with deterministic truncation")
