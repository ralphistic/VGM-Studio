import Foundation
import CoreGraphics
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

let rects:[(Int,CGRect)] = [(1,CGRect(x:20,y:30,width:12,height:10)),(2,CGRect(x:34,y:30,width:12,height:10)),(3,CGRect(x:70,y:60,width:10,height:10))]
require(RollMath.hit(CGPoint(x:31,y:35),rects:rects)==1,"Exact hit lost to neighbor")
require(RollMath.hit(CGPoint(x:35,y:35),rects:rects)==2,"Second note hit incorrect")
require(RollMath.hit(CGPoint(x:90,y:90),rects:rects)==nil,"Empty hit selected note")
require(RollMath.box(CGPoint(x:48,y:45),CGPoint(x:18,y:25),rects:rects)==Set([1,2]),"Reverse marquee failed")
let anchor=RollMath.anchoredOffset(point:180,origin:68,oldOffset:100,oldScale:10,newScale:30,extent:1800,viewport:300)
require(abs((180-68+anchor)/30-(180-68+100)/10)<0.0001,"Pinch anchor drift")
let moved=RollMath.transform(overlap,ids:[n.id,99],dt:441,dp:1,resize:100)
require(moved.allSatisfy{$0.offset==441 && $0.shift==1 && $0.resize==100},"Group transform failed")
require(RollMath.transform(overlap,ids:[],dt:100,dp:1,resize:10)==overlap,"Empty selection altered data")
require(RollMath.mask(count:8,muted:[1],soloed:[])==2,"Mute mask incorrect")
require(RollMath.mask(count:8,muted:[],soloed:[2])==251,"Solo mask incorrect")
require(RollMath.mask(count:8,muted:[2],soloed:[2])==255,"Mute precedence incorrect")
print("PASS: exact hit, empty hit, reverse marquee, anchored zoom, group edit, mute and solo masks")

// Two independent FM channels at different pitches, using the same audible fixture patch.
var dual=[UInt8](input.prefix(64))
func write(_ reg:Int,_ value:Int){dual += [0x52,UInt8(reg),UInt8(value)]}
for c in 0...1 {
    for o in [0,4,8,12] {write(0x30+o+c,1);write(0x40+o+c,o==12 ? 0:127);write(0x50+o+c,31);write(0x80+o+c,15)}
    write(0xb0+c,7);write(0xb4+c,192);write(0xa4+c,0x22);write(0xa0+c,c==0 ? 0x84:0x40)
}
dual += [0x61,0x44,0xac]
write(0x28,240);write(0x28,241)
dual += [0x61,0x44,0xac]
write(0x28,0);write(0x28,1)
dual += [0x61,0x44,0xac,0x66]
for i in 0..<4 {dual[4+i]=UInt8(truncatingIfNeeded:(dual.count-4)>>(8*i))}
let dualSource=Data(dual), dualScore=try FMScore.parse(dualSource)
require(dualScore.notes.count==2,"Two-channel fixture parse")
let unchanged=try dualScore.arrangement(source:dualSource,edited:dualScore.notes)
require(unchanged==dualSource,"Unedited arrangement not byte identical")
let dualEdited=RollMath.transform(dualScore.notes,ids:Set(dualScore.notes.filter{$0.channel==0}.map{$0.id}),dt:4410,dp:12,resize:0)
let dualOutput=try dualScore.arrangement(source:dualSource,edited:dualEdited)
let dualParsed=try FMScore.parse(dualOutput)
let oldOther=dualScore.notes.first{$0.channel==1}!, newOther=dualParsed.notes.first{$0.channel==1}!
require(oldOther.start==newOther.start && oldOther.end==newOther.end && oldOther.pitch==newOther.pitch && oldOther.patch==newOther.patch,"Unedited channel altered")
let editedVoice=dualParsed.notes.first{$0.channel==0}!
require(editedVoice.start==48510 && abs(editedVoice.pitch-dualScore.notes.first{$0.channel==0}!.pitch-12)<0.05,"Arrangement edit not encoded")
let dualPCM=try audio(dualOutput)
require(rms(dualPCM,55000,75000)>20,"Multichannel arrangement silent")
print("PASS: multichannel edit, unchanged channel and byte-identical no-edit source")

require(RollMath.reorder([0,1,2,6,8],from:6,to:1)==[0,6,1,2,8],"Move lane upward")
require(RollMath.reorder([0,1,2,6,8],from:1,to:8)==[0,2,6,8,1],"Move lane downward")
require(RollMath.reorder([0,1],from:4,to:0)==[0,1],"Invalid lane changed order")
var percussion=[UInt8](input.prefix(64))
func percPut(_ p:Int,_ v:Int){for i in 0..<4{percussion[p+i]=UInt8(truncatingIfNeeded:v>>(8*i))}}
percPut(12,3579545)
percussion += [0x50,0x84,0x50,0x20,0x50,0x90,0x52,0x2b,128]
percussion += [0x52,0x2a,130,0x70,0x52,0x2a,140,0x70,0x52,0x2a,120,0x70,0x52,0x2b,0]
percussion += [0x61,0x44,0xac,0x50,0x9f,0x66]
percPut(4,percussion.count-4);percPut(24,44103)
let percussionData=Data(percussion), percussionScore=try FMScore.parse(percussionData)
let drum=percussionScore.notes.first{$0.channel==6}!
let tone=percussionScore.notes.first{$0.channel==8}!
require(drum.start==0 && drum.end==3 && drum.patch==[0,130,1,140,2,120],"DAC clip extraction incorrect")
require(tone.start==0 && tone.end==44103 && tone.patch==[516,0],"PSG extraction incorrect")
let percussionMoved=RollMath.transform(percussionScore.notes,ids:[drum.id],dt:100,dp:0,resize:0)
let percussionOutput=try percussionScore.arrangement(source:percussionData,edited:percussionMoved)
let percussionParsed=try FMScore.parse(percussionOutput)
let newDrum=percussionParsed.notes.first{$0.channel==6}!
require(newDrum.start==100 && newDrum.end==103 && Array(newDrum.patch.prefix(6))==drum.patch,"DAC move failed")
let newTone=percussionParsed.notes.first{$0.channel==8}!
require(newTone.start==tone.start && newTone.end==tone.end && newTone.patch==tone.patch,"DAC edit damaged PSG")
let psgMoved=RollMath.transform(percussionScore.notes,ids:[tone.id],dt:100,dp:12,resize:0)
let psgOutput=try percussionScore.arrangement(source:percussionData,edited:psgMoved)
let psgParsed=try FMScore.parse(psgOutput)
let changedTone=psgParsed.notes.first{$0.channel==8}!
require(changedTone.start==100 && changedTone.patch[0]==258,"PSG timing/pitch edit failed")
require(psgParsed.notes.first{$0.channel==6}?.patch==drum.patch,"PSG edit damaged DAC")
print("PASS: lane reordering, PCM extraction and timing edit, PSG extraction and transposition, cross-channel preservation")

var instrument=FMInstrument.extract(dualScore.notes)[0]
require(FMInstrument.extract(dualScore.notes).count==1,"Duplicate patch extraction")
let before=instrument.patch
instrument.set(28,3,7,5)
require(instrument.value(28,0,7)==7 && instrument.value(28,3,7)==5,"Feedback field damaged algorithm")
require(instrument.patch.enumerated().allSatisfy{$0.offset==28 || $0.element==before[$0.offset]},"Unrelated register modified")
for slot in 0..<4 {instrument.set(4+slot,0,127,127)}
let assigned=instrument.applying(to:dualScore.notes,ids:[dualScore.notes[0].id])
require(assigned[0].patch==instrument.patch && assigned[1]==dualScore.notes[1],"Assignment damaged other voice")
let roundtrip=try JSONDecoder().decode(FMInstrument.self,from:JSONEncoder().encode(instrument))
require(roundtrip==instrument,"Instrument persistence round trip")
let mutedPatch=instrument.applying(to:score.notes,ids:[n.id])
let patchOutput=try score.arrangement(source:input,edited:mutedPatch)
let patchParsed=try FMScore.parse(patchOutput)
require(patchParsed.notes[0].patch==instrument.patch,"Patch not encoded in arrangement")
let quiet=try audio(patchOutput)
require(rms(quiet,55000,80000)<rms(original,55000,80000)*0.1,"Operator attenuation not audible")
require(instrument.applying(to:percussionScore.notes,ids:[drum.id,tone.id])==percussionScore.notes,"Non-FM voices mutated")
let range=RollMath.pitchRange([60,67,72])
let step=RollMath.semitoneHeight(range,height:120)
require(abs(RollMath.pitchY(60,range:range,height:120)-RollMath.pitchY(61,range:range,height:120)-step)<0.001,"Semitone grid geometry")
require(RollMath.pitchDelta(-step,step:step)==1 && RollMath.pitchDelta(step,step:step)==(-1),"Vertical snap")
print("PASS: FM extraction, bitfields, assignment, JSON, encoded patch, audible attenuation, semitone snapping")

// Exercise the same project reader and WAV export used by the iPhone interface.
let projectEdits = dualEdited.filter { $0.channel == 0 }.map { note -> FMNote in
    var changed = note
    changed.patch[16] = (changed.patch[16] + 1) & 255
    return changed
}
let customLayout = StudioLayout(order: Array(StudioLayout.lanes.reversed()), height: 1.5, laneHeights: [0: 2])
let session = StudioProject(title: "Boss remix", source: dualSource, notes: projectEdits, layout: customLayout, muted: [1], soloed: [0])
let (restoredSession, restoredScore) = try StudioProject.open(session.encode())
require(restoredSession == session && restoredScore.notes == dualScore.notes, "Project did not restore edits and original source")
let restoredAudioSource = try restoredScore.arrangement(source: restoredSession.source, edited: restoredSession.notes)
let restoredEditedScore = try FMScore.parse(restoredAudioSource)
require(restoredEditedScore.notes.count == 1 && restoredEditedScore.notes.first?.start == 48510, "Saved deletion or note move did not survive")
require(restoredEditedScore.notes.first?.patch[16] == projectEdits.first?.patch[16], "Saved FM instrument edit did not survive")

func rejectsProject(_ project: StudioProject) -> Bool {
    do { _ = try StudioProject.open(project.encode()); return false }
    catch { return true }
}
require(rejectsProject(StudioProject(title: "bad IDs", source: dualSource, notes: projectEdits + projectEdits)), "Duplicate project IDs accepted")
let firstFormat = StudioProject(title: "notes only", source: dualSource, notes: projectEdits)
let (openedFirstFormat, _) = try StudioProject.open(firstFormat.encode())
require(openedFirstFormat == firstFormat && openedFirstFormat.layout == nil, "Earlier sessions did not restore")
require(rejectsProject(StudioProject(title: "bad order", source: dualSource, notes: projectEdits, layout: StudioLayout(order: [0,0]))), "Invalid lane order accepted")
var badPatch = projectEdits[0]
badPatch.patch = [400]
require(rejectsProject(StudioProject(title: "bad patch", source: dualSource, notes: [badPatch])), "Invalid FM patch accepted")
var badTiming = projectEdits[0]
badTiming.offset = Int.max
require(rejectsProject(StudioProject(title: "bad timing", source: dualSource, notes: [badTiming])), "Overflowing timing was accepted")

let testDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let testWAV = testDir.appendingPathComponent("edited.wav")
let partialFrames = 88200
let exported = try renderWAV(restoredAudioSource, to: testWAV, frameLimit: partialFrames, exactLength: true)
let wave = [UInt8](try Data(contentsOf: exported.url))
require(String(decoding: wave[0..<4], as: UTF8.self) == "RIFF" && String(decoding: wave[8..<12], as: UTF8.self) == "WAVE", "Edited export has invalid WAV header")
require(wave.count == 44 + partialFrames*4 && exported.seconds == 2, "Edited WAV frame count is wrong")
func wavePCM(_ bytes: [UInt8]) -> [Int16] {
    stride(from: 44, to: bytes.count, by: 2).map { i in
        Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i+1]) << 8))
    }
}
require(rms(wavePCM(wave), 54000, 65000) > 20, "Edited audio is silent")
let mutedFile = testDir.appendingPathComponent("muted.wav")
_ = try renderWAV(restoredAudioSource, to: mutedFile, muteMask: Int32.max, frameLimit: partialFrames, exactLength: true)
let exportedQuiet = wavePCM([UInt8](try Data(contentsOf: mutedFile)))
require(rms(exportedQuiet, 54000, 65000) < 5, "WAV export ignored mute")
try FileManager.default.removeItem(at: testDir)
print("PASS: portable source and edit round-trip, malformed project rejection, audible edited WAV and mix export")

// A legal lead-in of 61 seconds must not truncate notes or WAV data.
var lateSource = [UInt8](dualSource)
var leadIn = [UInt8]()
var remainingLead = 61 * 44100
while remainingLead > 0 {
    let count = min(65535, remainingLead)
    leadIn += [0x61, UInt8(truncatingIfNeeded: count), UInt8(count >> 8)]
    remainingLead -= count
}
lateSource.insert(contentsOf: leadIn, at: 64)
for i in 0..<4 { lateSource[4+i] = UInt8(truncatingIfNeeded: (lateSource.count-4)>>(8*i)) }
let later = Data(lateSource)
let longScore = try FMScore.parse(later)
require(longScore.notes.count == 2 && longScore.notes.first?.start == 62 * 44100, "Notes after one minute were lost")
let longNotes = RollMath.transform(longScore.notes, ids: [longScore.notes[0].id], dt: 100, dp: 1, resize: 0)
require(longNotes[0].offset == 100, "After-one-minute notes cannot be moved right")
let longArrangement = try longScore.arrangement(source: later, edited: longNotes)
let longOutput = try FMScore.parse(longArrangement)
require(longOutput.notes.first { $0.channel == longNotes[0].channel }?.start == 62*44100+100, "Late edit missing from rebuilt stream")
try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let longFile = testDir.appendingPathComponent("long.wav")
let longRender = try renderWAV(longArrangement, to: longFile, frameLimit: longScore.duration, exactLength: true)
let longBytes = try longFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
require(longRender.seconds > 60 && longBytes == 44 + longScore.duration*4, "Long WAV was truncated")
try FileManager.default.removeItem(at: testDir)
print("PASS: after-one-minute Genesis edits, arrangement reconstruction and streamed WAV")

func spcFixture() -> Data {
    var spc = [UInt8](repeating: 0, count: 0x10200)
    spc.replaceSubrange(0..<35, with: Array("SNES-SPC700 Sound File Data v0.30".utf8) + [0x1a,0x1a])
    spc[0x24] = 30
    spc[0x26] = 2  // initial PC = $0200
    // Execute real SPC700 code: set pitch and sample, key on, change pitch, key off, spin.
    var program = [UInt8]()
    func writeDSP(_ address: UInt8, _ data: UInt8) { program += [0x8f,address,0xf2,0x8f,data,0xf3] }
    writeDSP(2, 0x34); writeDSP(3, 0x12); writeDSP(4, 2)
    writeDSP(0x4c, 1); writeDSP(2, 0x50); writeDSP(0x5c, 1)
    program += [0x2f,0xfe]
    spc.replaceSubrange(0x300..<(0x300 + program.count), with: program)
    spc[0x1015d] = 0x20
    spc.replaceSubrange(0x2108..<0x210c, with: [0x00,0x30,0x00,0x30])
    spc.replaceSubrange(0x3100..<0x3109, with: [0x03,0x11,0x22,0x33,0x44,0x55,0x66,0x77,0x88])
    return Data(spc)
}
let snes = try SPCAnalysis.analyze(spcFixture(), seconds: 0.1)
let snesRepeat = try SPCAnalysis.analyze(spcFixture(), seconds: 0.1)
require(snes.notes == snesRepeat.notes && snes.samples == snesRepeat.samples, "SPC trace not deterministic")
require(snes.notes.count == 1 && snes.notes[0].voice == 0 && snes.notes[0].source == 2, "SPC key-on or source register lost")
require(snes.notes[0].start > 0 && snes.notes[0].end > snes.notes[0].start && snes.notes[0].end < 1000, "SPC key timing incorrect")
require(snes.notes[0].pitch.map(\.rate) == [0x1234,0x1250], "SPC pitch change lost")
require(snes.samples.count == 1 && snes.samples[0].id == 2 && snes.samples[0].brr.count == 9 && snes.samples[0].loopByteOffset == 0, "SPC BRR sample or loop extraction incorrect")
print("PASS: native SPC700 execution, reproducible voice and pitch trace, and original BRR sample extraction")

func audibleSPC() -> Data {
    var spc = [UInt8](spcFixture())
    let program: [UInt8] = [0x8f,0x4c,0xf2,0x8f,1,0xf3,0x2f,0xfe]
    spc.replaceSubrange(0x300..<(0x300 + program.count), with: program)
    spc[0x10100] = 127; spc[0x10101] = 127
    spc[0x10103] = 8; spc[0x10104] = 2; spc[0x10107] = 127
    spc[0x1010c] = 127; spc[0x1011c] = 127
    spc.replaceSubrange(0x3100..<0x3109, with: [0xa3,0x03,0x56,0x76,0x53,0x0d,0xba,0x9a,0xbd])
    return Data(spc)
}
let soundSPC = audibleSPC()
let originalSNES = try SPCAnalysis.render(soundSPC, seconds: 0.2, shifts: [:])
let octaveSNES = try SPCAnalysis.render(soundSPC, seconds: 0.2, shifts: [0:12])
let unusedSNES = try SPCAnalysis.render(soundSPC, seconds: 0.2, shifts: [42:12])
let silentSNES = try SPCAnalysis.render(soundSPC, seconds: 0.2, shifts: [0:12], muteMask: 0xff)
let originalHz = hz(originalSNES, start: 800, end: 5600)
let octaveHz = hz(octaveSNES, start: 800, end: 5600)
require(rms(originalSNES, 800, 5600) > 100 && rms(octaveSNES, 800, 5600) > 100, "SNES render silent")
require(abs(octaveHz/originalHz - 2) < 0.03, "SNES native pitch edit did not yield a doubled fundamental")
require(originalSNES == unusedSNES, "Unselected SNES note changed")
require(rms(silentSNES, 800, 5600) < 2, "SNES render ignored mute")
try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let snesWAV = testDir.appendingPathComponent("edited-snes.wav")
try writeSNESWAV(octaveSNES, to: snesWAV)
let snesWave = [UInt8](try Data(contentsOf: snesWAV))
require(snesWave.count == 44 + 6400*4 && snesWave[24] == 0 && snesWave[25] == 125, "SNES WAV sample rate or frame count incorrect")
require(wavePCM(snesWave) == octaveSNES, "SNES WAV does not match rendered output")
try FileManager.default.removeItem(at: testDir)
print("PASS: native SNES octave transposition, unselected-note preservation, mute, and 32 kHz edited WAV")

let snesProject = StudioProject(title: "SNES edit", source: soundSPC, notes: [], muted: [], soloed: [0], spcPitch: [0:12])
let (reopenedSNES, genesisScore) = try StudioProject.openAny(snesProject.encode())
require(reopenedSNES == snesProject && genesisScore == nil, "SNES project lost source or saved edits")
let reopenedAudioSNES = try SPCAnalysis.render(reopenedSNES.source, seconds: 0.2, shifts: reopenedSNES.spcPitch ?? [:])
require(reopenedAudioSNES == octaveSNES, "Reopened SNES project changed the edited sound")
print("PASS: SNES project restores the original SPC, pitch edits, and mix")

let originalBRR = try SPCAnalysis.analyze(soundSPC, seconds: 0.2).samples[0]
let reusable = BRRInstrument(name: "SNES loop", brr: originalBRR.brr, loopByteOffset: originalBRR.loopByteOffset)
require(reusable.valid, "Original looping BRR did not enter the library")
let linkedLibrary = BRRInstrument.library(try JSONEncoder().encode([reusable]))
require(linkedLibrary == [reusable], "Shared BRR library did not round-trip")
let brrLower = try reusable.voice(midi: 48, duration: 0.2)
let brrHigher = try reusable.voice(midi: 60, duration: 0.2)
let brrRatio = hz(brrHigher, start: 800, end: 5600)/hz(brrLower, start: 800, end: 5600)
require(rms(brrLower, 800, 5600)>100 && abs(brrRatio-2)<0.03, "Reusable BRR instrument does not track pitch")
let mixIDs: Set<Int> = [dualScore.notes[0].id]
let clips = try BRRMixClip.replacement(reusable, notes: dualScore.notes, ids: mixIDs, muteMask: 0)
require(clips.count == 1 && clips[0].start == 44100, "BRR replacement lost Genesis note timing")
let unselected = dualScore.notes.filter { !mixIDs.contains($0.id) }
let preserved = try dualScore.arrangement(source: dualSource, edited: unselected)
let preservedScore = try FMScore.parse(preserved)
require(preservedScore.notes.count == 1 && preservedScore.notes[0].channel == unselected[0].channel
        && preservedScore.notes[0].patch == unselected[0].patch, "BRR replacement damaged the untouched Genesis voice")
try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let replacement = testDir.appendingPathComponent("mixed.wav")
_ = try renderWAV(preserved, to: replacement, frameLimit: 88200, exactLength: true, brrClips: clips)
let mixedPCM = wavePCM([UInt8](try Data(contentsOf: replacement)))
require(rms(mixedPCM, 50000, 60000)>100, "BRR overlay inaudible in exported Genesis mix")
let brrClipPCM = try reusable.voice(midi: 60, duration: 0.06)
var block = [Int16](repeating: 0, count: 4000)
BRRMixClip.mix([.init(start: 300, frames: 500, pcm: brrClipPCM)], at: 0, count: 2000, into: &block)
require(block[0..<600].allSatisfy{$0==0} && block[1600..<4000].allSatisfy{$0==0}, "BRR overlay leaked outside note")
try FileManager.default.removeItem(at: testDir)
print("PASS: shared instrument library, hardware BRR loop and pitch, and Genesis/SNES full mix replacement")

let replacementTrace = try SPCAnalysis.analyze(soundSPC, seconds: 0.2)
let replacedSNES = try SPCAnalysis.render(soundSPC, seconds: 0.2, shifts: [:], replace: [replacementTrace.notes[0].id])
require(rms(replacedSNES, 800, 5600) < 2, "SNES note removal left original sample under the FM replacement")
let reverseMix = try FMSPCReplacement.preview(source: soundSPC, seconds: 0.2, note: replacementTrace.notes[0],
                                              shifts: [:], muteMask: 0, instrument: FMInstrument(name: "FM", patch: n.patch), root: 60)
require(reverseMix.count == originalSNES.count && rms(reverseMix, 800, 4800) > 20, "Genesis patch did not sound in SNES preview mix")
require(abs(hz(reverseMix, start: 800, end: 4800) * 32000 / 44100 - 130.81) < 12, "Reverse replacement incorrect onset pitch")
print("PASS: Genesis FM replaces a selected SNES note at the expected pitch")

let storedSwap = StudioBRRAssignment(ids: mixIDs, instrument: reusable)
let portableBRR = StudioProject(title: "Cross-console Genesis", source: dualSource, notes: dualScore.notes, brrAssignment: storedSwap)
let (reopenedBRR, _) = try StudioProject.open(portableBRR.encode())
require(reopenedBRR.brrAssignment == storedSwap, "Genesis cross-console assignment did not survive save/reopen")
// Extract SNES bytes, shape and rename them, then hear the same saved instrument in a Genesis export.
var rawTwoBlocks = reusable.brr + reusable.brr
rawTwoBlocks[0] &= 0xfc
var shaped = BRRInstrument(name: "Boss variant", brr: rawTwoBlocks, loopByteOffset: 0)
shaped.shape = BRRShape(startBlock: 0, endBlock: 1, attackMS: 70, decayMS: 40,
                        sustainPercent: 55, releaseMS: 100)
require(shaped.valid && shaped.name == "Boss variant", "Edited instrument is invalid")
require(shaped.selectedSample().bytes.count == 9 && shaped.selectedSample().loop == 0 &&
        shaped.selectedSample().bytes[0] & 3 == 3, "Tail trim broke the retained BRR loop")
var cropped = shaped
cropped.shape?.startBlock = 1; cropped.shape?.endBlock = 2
require(cropped.selectedSample().loop == nil && cropped.selectedSample().bytes[0] & 3 == 1 &&
        cropped.brr == rawTwoBlocks, "Onset trim did not turn a removed loop into a one-shot")
var malformed = shaped
malformed.shape?.endBlock = Int.max
require(!malformed.valid, "Invalid BRR range accepted")
let shapedPCM = try shaped.voice(midi: 60, duration: 0.2)
require(shapedPCM.count == 19_200, "ADSR render must use the precise gate plus release frame count: \(shapedPCM.count / 2)")
let attackLevel = rms(shapedPCM, 20, 300), originalAttack = rms(brrHigher, 20, 300)
let releaseLevel = rms(shapedPCM, 6600, 7100), releaseEnd = rms(shapedPCM, 9350, 9580)
require(attackLevel < originalAttack * 0.3, "ADSR attack did not ramp: \(attackLevel) vs \(originalAttack)")
require(releaseLevel > 10 && releaseEnd < releaseLevel * 0.3,
        "ADSR release did not fade: early \(releaseLevel), late \(releaseEnd)")
let shapeLibrary = BRRInstrument.library(try JSONEncoder().encode([reusable, shaped, malformed]))
require(shapeLibrary == [reusable, shaped], "Shaped library serialization or validation failed")
let originalShapedSwaps = [StudioBRRAssignment(ids: mixIDs, instrument: shaped)]
let shapedSession = StudioProject(title: "Shaped instrument", source: dualSource, notes: dualScore.notes,
                                  brrGroups: originalShapedSwaps)
let (restoredShape, restoreShapeScore) = try StudioProject.open(shapedSession.encode())
require(restoredShape.resolvedBRR == originalShapedSwaps, "Renamed, shaped BRR lost on project reopen")
let shapedMix = try BRRMixClip.replacements(restoredShape.resolvedBRR, notes: restoreShapeScore.notes, muteMask: 0)
require(shapedMix.count == 1 && shapedMix[0].frames > clips[0].frames && shapedMix[0].pcm != clips[0].pcm,
        "Reopened Genesis replacement ignored sample settings")
try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let shapedWAV = testDir.appendingPathComponent("shaped.wav")
_ = try renderWAV(preserved, to: shapedWAV, frameLimit: 88200, exactLength: true, brrClips: shapedMix)
let shapedWAVPCM = wavePCM([UInt8](try Data(contentsOf: shapedWAV)))
require(shapedWAVPCM != mixedPCM && rms(shapedWAVPCM, 50000, 60000) > 30,
        "Export did not audibly use the shaped BRR")
try FileManager.default.removeItem(at: testDir)
print("PASS: renameable BRR library, non-destructive start/end and ADSR, Genesis project reload and audible WAV")
let storedFM = StudioFMAssignment(id: 0, instrument: FMInstrument(name: "FM", patch: n.patch), root: 60)
let portableFM = StudioProject(title: "Cross-console SNES", source: soundSPC, notes: [], spcPitch: [:], fmAssignment: storedFM)
let (reopenedFM, _) = try StudioProject.openAny(portableFM.encode())
require(reopenedFM.fmAssignment == storedFM, "SNES cross-console assignment did not survive save/reopen")
print("PASS: embedded instrument assignments round-trip on both consoles")

let timingProbe = try SPCAnalysis.analyze(soundSPC, seconds: 0.2)
let firstSNESNote = timingProbe.notes[0]
let moveTrim = SPCTimingEdit().updated(firstSNESNote, frames: 6400, move: 3200, resize: -4400)
let movedSpan = moveTrim.bounds(firstSNESNote, frames: 6400)
require(movedSpan.lowerBound >= 3200 && movedSpan.count < 2200, "Timing controls did not retain the move and trim")
let timedMix = try SPCTimingMix.render(source: soundSPC, analysis: timingProbe, shifts: [:], edits: [firstSNESNote.id:moveTrim], muteMask: 0)
require(rms(timedMix, 300, 2000) < 5 && rms(timedMix, 3500, 4700) > 100 && rms(timedMix, 5600, 6300) < 5, "Moved and trimmed SNES note is not in the expected window")
let retimedHz = hz(timedMix, start: 3500, end: 4700)
require(abs(retimedHz/originalHz - 1) < 0.05, "SNES timing edit retuned or stretched the note")
let unchangedTiming = try SPCTimingMix.render(source: soundSPC, analysis: timingProbe, shifts: [:], edits: [:], muteMask: 0)
require(unchangedTiming == originalSNES, "No-edit SNES render changed")
let clampedMove = SPCTimingEdit().updated(firstSNESNote, frames: 6400, move: 80000, resize: -1000)
require(clampedMove.bounds(firstSNESNote, frames: 6400).upperBound == 6400, "Timing edit exceeds the preview")
let storedTiming = StudioProject(title: "SNES timing", source: soundSPC, notes: [], spcPitch: [:], spcTiming: [firstSNESNote.id:moveTrim])
let (restoredTiming, _) = try StudioProject.openAny(storedTiming.encode())
require(restoredTiming.spcTiming == storedTiming.spcTiming, "SNES timing did not survive saving")
print("PASS: native-captured SNES note move and trim, preserved pitch, no-edit equivalence, and saved timing")

func finiteSPCNote() -> Data {
    var spc = [UInt8](audibleSPC())
    var cpu: [UInt8] = [0x8f,0x4c,0xf2,0x8f,1,0xf3]
    // DEC X/BNE loop, repeated long enough to establish sample playback.
    for _ in 0..<20 { cpu += [0xcd,0,0x1d,0xd0,0xfd] }
    cpu += [0x8f,0x5c,0xf2,0x8f,1,0xf3,0x2f,0xfe]
    spc.replaceSubrange(0x300..<(0x300 + cpu.count), with: cpu)
    return Data(spc)
}
let finiteSPC = finiteSPCNote()
let finiteTrace = try SPCAnalysis.analyze(finiteSPC, seconds: 0.25)
let finiteNote = finiteTrace.notes[0]
let sustainedEdit = SPCTimingEdit().updated(finiteNote, frames: 8000, resize: 3200)
require(sustainedEdit.trim == 3200, "Lengthen refused valid half-second sustain window")
let finitePCM = try SPCAnalysis.render(finiteSPC, seconds: 0.25, shifts: [:])
let sustainedPCM = try SPCTimingMix.render(source: finiteSPC, analysis: finiteTrace, shifts: [:],
                                            edits: [finiteNote.id:sustainedEdit], muteMask: 0)
let finiteEnd = Int(finiteNote.end / 32)
require(finiteEnd < 2000 && rms(finitePCM, finiteEnd+600, finiteEnd+2100) < 10, "SPC hold fixture did not release")
require(rms(sustainedPCM, finiteEnd+600, finiteEnd+2100)>100, "Native DSP hold did not sustain looping note")
let heldPitch = hz(sustainedPCM, start:finiteEnd+600, end:finiteEnd+2100)
require(abs(heldPitch/originalHz - 1) < 0.05, "Native hold changed pitch")
print("PASS: hardware-DSP sustain extension past the original SPC key-off at unchanged pitch")

func phraseSPC() -> Data {
    var spc = [UInt8](audibleSPC())
    // A second voice uses the same native BRR but differs in pitch and panning.
    spc[0x10110] = 40; spc[0x10111] = 110
    spc[0x10113] = 12; spc[0x10114] = 2; spc[0x10117] = 127
    var cpu: [UInt8] = []
    func dsp(_ reg: UInt8, _ value: UInt8) { cpu += [0x8f,reg,0xf2,0x8f,value,0xf3] }
    func wait(_ count: Int) { for _ in 0..<count { cpu += [0xcd,0,0x1d,0xd0,0xfd] } }
    dsp(0x4c,3); wait(27); dsp(0x5c,3); wait(24); dsp(0x5c,0)
    dsp(0x4c,1); wait(25); dsp(0x5c,1); cpu += [0x2f,0xfe]
    spc.replaceSubrange(0x300..<(0x300+cpu.count),with: cpu)
    return Data(spc)
}
let phraseSource = phraseSPC()
let phraseTrace = try SPCAnalysis.analyze(phraseSource, seconds: 0.2)
let phraseVoice0 = phraseTrace.notes.filter { $0.voice == 0 }
let phraseVoice1 = phraseTrace.notes.filter { $0.voice == 1 }
require(phraseVoice0.count == 2 && phraseVoice1.count == 1, "Whole-voice fixture was not traced")
let voice0IDs = Set(phraseVoice0.map(\.id))
let voice1IDs = Set(phraseVoice1.map(\.id))
let instrumentA = FMInstrument(name: "Phrase FM", patch: n.patch)
let instrumentB = FMInstrument(name: "Other FM", patch: n.patch)
let assignedA = StudioFMGroup(ids: voice0IDs, instrument: instrumentA, root: 60)
let assignedB = StudioFMGroup(ids: voice1IDs, instrument: instrumentB, root: 72)
let multiGroups = StudioFMGroup.applying(assignedB, to: [assignedA])
require(multiGroups.count == 2 && StudioFMGroup.checkedIDs(multiGroups) == voice0IDs.union(voice1IDs), "Applying a second FM patch lost the first voice")
let switched = StudioFMGroup.applying(.init(ids: [phraseVoice0[0].id], instrument: instrumentB, root: 72), to: multiGroups)
require(switched.count == 2 && switched.contains { $0.ids == [phraseVoice0[1].id] && $0.instrument == instrumentA }, "Partial overwrite removed neighboring FM notes")
require(StudioFMGroup.checkedIDs([assignedA, assignedA]) == nil, "Overlapping assignment groups accepted")
let mixedPhrase = try FMSPCReplacement.mix(source: phraseSource, seconds: 0.2, notes: phraseTrace.notes, shifts: [:], muteMask: 0, groups: multiGroups)
let onlyFirstPhrase = try FMSPCReplacement.mix(source: phraseSource, seconds: 0.2, notes: phraseTrace.notes, shifts: [:], muteMask: 0, groups: [assignedA])
let phraseSecond = Int(phraseVoice0.last!.start/32)
let phraseSecondEnd = Int(phraseVoice0.last!.end/32)
require(mixedPhrase != onlyFirstPhrase, "Second assignment did not alter the combined mix")
require(rms(mixedPhrase, phraseSecond+80, phraseSecondEnd-30)>20, "Second note of the phrase was not rendered")
let groupedSPCProject = StudioProject(title: "Whole voice", source: phraseSource, notes: [], spcPitch: [:], fmGroups: multiGroups)
let (reopenedGroupedSPC, _) = try StudioProject.openAny(groupedSPCProject.encode())
require(reopenedGroupedSPC.resolvedFM == multiGroups && reopenedFM.resolvedFM.count == 1, "Grouped or older SNES swaps do not restore")
let brOther = BRRInstrument(name: "Different root", brr: reusable.brr, loopByteOffset: reusable.loopByteOffset, root: 72)
let secondBRR = StudioBRRAssignment(ids: [dualScore.notes.last!.id], instrument: brOther)
let bothBRR = StudioBRRAssignment.applying(secondBRR, to: [storedSwap])
let bothBRRClips = try BRRMixClip.replacements(bothBRR, notes: dualScore.notes, muteMask: 0)
require(bothBRR.count == 2 && bothBRRClips.count == 2 && bothBRRClips[0].pcm != bothBRRClips[1].pcm, "Distinct Genesis BRR assignments did not render")
let multiGenesis = StudioProject(title: "Several BRR voices", source: dualSource, notes: dualScore.notes, brrGroups: bothBRR)
let (reopenedMultiGenesis, _) = try StudioProject.open(multiGenesis.encode())
require(reopenedMultiGenesis.resolvedBRR == bothBRR && reopenedBRR.resolvedBRR == [storedSwap], "Grouped or older Genesis swaps do not restore")
print("PASS: whole SNES phrase and voice rendering, independent swaps, partial reassignment, and old/new project compatibility")

let bendFixture = FMNote(id: 12345, channel: 0, start: 0, end: 44100, pitch: 60, patch: n.patch)
let bendScore = FMScore(notes: [bendFixture], clock: 7670453, duration: 44100)
let bentVGM = try bendScore.audition(channel: 0, edited: [bendFixture], bends: [bendFixture.id:[.init(tick: 22050, pitch: 72)]])
let bentAudio = try audio(bentVGM)
let beforeBend = hz(bentAudio, start: 4000, end: 18000)
let afterBend = hz(bentAudio, start: 25000, end: 40000)
require(beforeBend > 100 && abs(afterBend / beforeBend - 2) < 0.06, "FM pitch changes did not update the sounding note")
print("PASS: SPC-derived FM pitch curves retune sounding notes without retrigger")

var streamedWindow: [Int16] = []
var largestSPCBlock = 0
try SPCAnalysis.stream(soundSPC, frames: 715..<5145) { _, pcm in
    largestSPCBlock = max(largestSPCBlock,pcm.count/2)
    streamedWindow.append(contentsOf: pcm)
}
require(streamedWindow == Array(originalSNES[1430..<10290]) && largestSPCBlock <= 1024, "SPC stream window changed PCM or exceeded its block size")

func longSPCFix() -> Data {
    var spc = [UInt8](audibleSPC())
    spc[0x23] = 0x1a // ID666 present
    spc.replaceSubrange(0xa9..<0xac, with: Array("080".utf8))
    spc.replaceSubrange(0xac..<0xb0, with: Array("2000".utf8))
    spc[0x10110] = 60; spc[0x10111] = 100
    spc[0x10113] = 12; spc[0x10114] = 2; spc[0x10117] = 127
    // Three nested compact SPC700 CPU loops delay the two real key-ons past 60 seconds.
    let program: [UInt8] = [0xe8,220,0x8d,210,0xcd,0,0x1d,0xd0,0xfd,0xdc,0xd0,0xf8,0x9c,0xd0,0xf3,
                            0x8f,0x4c,0xf2,0x8f,3,0xf3,0x2f,0xfe]
    spc.replaceSubrange(0x300..<(0x300+program.count),with: program)
    return Data(spc)
}
let taggedSPC = longSPCFix()
let longProfile = try SPCPlaybackProfile.read(taggedSPC)
require(longProfile.musicFrames == 80*32000 && longProfile.fadeFrames == 2*32000, "Emulator’s ID666 duration or fade misread")
let longSPCTrace = try SPCAnalysis.analyze(taggedSPC, seconds: longProfile.seconds)
require(longSPCTrace.notes.count == 2, "Long SPC fixture did not yield two voices")
let lateVoice0 = longSPCTrace.notes[0], lateVoice1 = longSPCTrace.notes[1]
let lateOnset = Int(lateVoice0.start/32)
require(lateOnset > 60*32000 && lateOnset < 80*32000, "SNES voice trace did not reach the tagged song’s late region")
let longTrim = SPCTimingEdit().updated(lateVoice0,frames:longProfile.frames,move:8000,resize:-16000)
let lateGroup = StudioFMGroup(ids:[lateVoice1.id],instrument:instrumentB,root:60)
try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let longSNESWAV = testDir.appendingPathComponent("late-spc.wav")
let longSPCResult = try SPCStreamingExport.render(taggedSPC,profile:longProfile,to:longSNESWAV,analysis:longSPCTrace,
                                                 shifts:[lateVoice0.id:3],timing:[lateVoice0.id:longTrim],swaps:[lateGroup])
let longSpcSize = try longSNESWAV.resourceValues(forKeys:[.fileSizeKey]).fileSize
require(longSPCResult.seconds == 82 && longSpcSize == 44+82*32000*4,
        "Streamed SPC file truncated tagged duration or fade")
func snesWindow(_ url: URL, _ range: Range<Int>) throws -> [Int16] {
    let file = try FileHandle(forReadingFrom:url)
    defer { try? file.close() }
    try file.seek(toOffset:UInt64(44+range.lowerBound*4))
    let bytes = try file.read(upToCount:range.count*4) ?? Data()
    return bytes.withUnsafeBytes { raw in stride(from:0,to:raw.count,by:2).map {
        Int16(littleEndian:raw.loadUnaligned(fromByteOffset:$0,as:Int16.self))
    } }
}
let streamedLate = try snesWindow(longSNESWAV,(lateOnset+1600)..<(lateOnset+4800))
let streamedEnd = try snesWindow(longSNESWAV,(longProfile.frames-4)..<longProfile.frames)
require(rms(streamedLate,0,3000)>20 && streamedEnd.suffix(2).allSatisfy { $0==0 }, "Late SPC edit or metadata ending fade missing")
try FileManager.default.removeItem(at: testDir)
print("PASS: 1,024-frame SPC windows, tagged length and fade, late trace and mixed timing/FM edit in an 82-second WAV")

try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: false)
let originalSPCURL = testDir.appendingPathComponent("full-original-spc.wav")
let originalSPCResult = try SPCStreamingExport.render(taggedSPC,profile:longProfile,to:originalSPCURL)
let originalLateNative = try snesWindow(originalSPCURL,(lateOnset+1600)..<(lateOnset+4800))
let originalFadeEnd = try snesWindow(originalSPCURL,(longProfile.frames-4)..<longProfile.frames)
require(originalSPCResult.seconds == 82 && rms(originalLateNative,0,3000)>20 && originalFadeEnd.suffix(2).allSatisfy{$0==0},
        "Original long SPC fallback playback file lost late music or the tagged fade")
require(originalLateNative != streamedLate, "Late edits did not change the full-length WAV")
try FileManager.default.removeItem(at: testDir)
print("PASS: original 82-second SPC playback WAV, audible late section, and independent edited WAV")

func gzipFixture(_ source: Data) throws -> Data {
    var z = z_stream()
    require(deflateInit2_(&z, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY,
                          zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK, "gzip fixture initialization")
    defer { deflateEnd(&z) }
    var result = Data()
    var block = [UInt8](repeating: 0,count:4096)
    return source.withUnsafeBytes { raw in
        z.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
        z.avail_in = UInt32(raw.count)
        while true {
            let size = block.count
            let status = block.withUnsafeMutableBufferPointer { buf in
                z.next_out = buf.baseAddress
                z.avail_out = UInt32(size)
                return deflate(&z,Z_FINISH)
            }
            result.append(contentsOf: block.prefix(size-Int(z.avail_out)))
            if status == Z_STREAM_END { return result }
            require(status == Z_OK, "gzip fixture compression")
        }
    }
}

func rejectsVGZ(_ bytes: Data, limit: Int = StudioProject.sourceLimit, message: String) {
    do {
        _ = try VGZImport.source(bytes, fileExtension: "vgz", outputLimit: limit)
        fatalError("VGZ should reject: " + message)
    } catch { require(error.localizedDescription.contains(message), "Wrong VGZ error: " + error.localizedDescription) }
}

let gzipVGM = try gzipFixture(dualSource)
let normalizedVGM = try VGZImport.source(gzipVGM, fileExtension: "VGZ")
require(normalizedVGM == dualSource, "VGZ unpacking changed original commands")
let exactlyBoundedVGM = try VGZImport.source(gzipVGM, fileExtension: "vgz", outputLimit: dualSource.count)
require(exactlyBoundedVGM == dualSource,"Valid VGZ at the size limit was rejected")
rejectsVGZ(gzipVGM,limit:dualSource.count-1,message:"expands beyond")
rejectsVGZ(Data(gzipVGM.dropLast(5)),message:"corrupt or incomplete")
var badCRC = gzipVGM; badCRC[badCRC.count-8] ^= 0x01
rejectsVGZ(badCRC,message:"corrupt or incomplete")
rejectsVGZ(gzipVGM + gzipVGM,message:"Unexpected data")
rejectsVGZ(Data("invalid".utf8),message:"not a valid gzip-compressed VGM")
let notMusicGzip = try gzipFixture(Data("not music".utf8))
rejectsVGZ(notMusicGzip,message:"does not contain a VGM")
let expandedFixture = Data("Vgm ".utf8) + Data(repeating: 0,count:256_000)
let expansionGzip = try gzipFixture(expandedFixture)
rejectsVGZ(expansionGzip,limit:32_000,message:"expands beyond")

try FileManager.default.createDirectory(at:testDir,withIntermediateDirectories:false)
let rawImport = try StudioImport.prepare(dualSource,fileExtension:"vgm",title:"plain",to:testDir.appendingPathComponent("plain.wav"))
let packedImport = try StudioImport.prepare(gzipVGM,fileExtension:"vgz",title:"packed",to:testDir.appendingPathComponent("packed.wav"))
require(packedImport.source == rawImport.source && packedImport.score?.notes == rawImport.score?.notes && packedImport.editorError == nil,
        "App import paths disagree on VGZ notes")
let rawPreview = try Data(contentsOf:rawImport.render.url), packedPreview = try Data(contentsOf:packedImport.render.url)
require(packedPreview == rawPreview,"App import VGZ preview differs from raw VGM")
let fromPacked = try StudioProject(title:"Edited VGZ",source:packedImport.source,notes:dualEdited).encode()
let reopenedVGZProject = try StudioImport.prepare(fromPacked,fileExtension:"vgmstudio",title:"reopen",to:testDir.appendingPathComponent("reopened.wav"))
require(reopenedVGZProject.title == "Edited VGZ" && reopenedVGZProject.project?.notes == dualEdited
        && reopenedVGZProject.source == dualSource,"Project originating from VGZ lost edits or original VGM data")
let editedFromVGZ = try reopenedVGZProject.score!.arrangement(source:reopenedVGZProject.source,edited:reopenedVGZProject.project!.notes)
let editedFromRaw = try rawImport.score!.arrangement(source:rawImport.source,edited:dualEdited)
require(editedFromVGZ == editedFromRaw && editedFromVGZ != dualSource,"VGZ project did not produce the same edited arrangement")
let changedVGZWAV = try renderWAV(editedFromVGZ,to:testDir.appendingPathComponent("edited-vgz.wav"))
require((try Data(contentsOf:changedVGZWAV.url)) != rawPreview,"Edited VGZ export was the unedited sound")
try FileManager.default.removeItem(at:testDir)
print("PASS: direct VGZ import/waveform equivalence, bounded valid stream, corrupt/oversized rejection, project reload and edited WAV")

let pitchGrid = SPCRollGrid(pitches:[SPCRollGrid.pitch(rate:2048)])
let h = pitchGrid.rowHeight
require(pitchGrid.rows == (-18 ... -6), "SNES pitch grid drifted off the sample-relative reference")
let gridDistance = pitchGrid.y(-12)-pitchGrid.y(-11)
require(abs(gridDistance-h)<0.0001, "SNES displayed row spacing is not one semitone")
require(pitchGrid.edit(axis:.pitch,dx:90,dy:-0.49*h,framesPerPoint:100,initialShift:0) == .pitch(0), "Sub-semitone drag snapped too early")
require(pitchGrid.edit(axis:.pitch,dx:90,dy:-1.51*h,framesPerPoint:100,initialShift:0) == .pitch(2), "Vertical drag did not snap by semitone")
require(pitchGrid.edit(axis:.pitch,dx:0,dy:-5*h,framesPerPoint:100,initialShift:23) == .pitch(1), "Pitch preview exceeded the render bounds")
require(pitchGrid.edit(axis:.time,dx:7,dy:-50,framesPerPoint:100,initialShift:0) == .time(700), "Horizontal timing drag leaked into pitch")
require(SPCRollGrid.axis(x:10,y:25) == .pitch && SPCRollGrid.axis(x:35,y:10) == .time && SPCRollGrid.axis(x:11,y:12) == nil, "Ambiguous drags did not preserve independent axes")
require(SPCRollGrid.frame(at:30,width:330,origin:100,visibleFrames:900) == 100
    && SPCRollGrid.frame(at:180,width:330,origin:100,visibleFrames:900) == 550,
    "Semitone labels shifted the selected timing position")

let melodyDragNote=FMNote(id:10381,channel:0,start:0,end:1000,pitch:126,patch:n.patch)
let noiseDragNote=FMNote(id:10382,channel:11,start:0,end:400,pitch:127,patch:[1,2])
let mixedDrag = RollMath.transform([melodyDragNote,noiseDragNote],ids:[melodyDragNote.id,noiseDragNote.id],dt:44,dp:4,resize:0)
require(mixedDrag[0].shift == 1 && mixedDrag[1].shift == 0 && mixedDrag.allSatisfy{$0.offset == 44},
        "Genesis mixed drag transposed percussion or failed to preserve timing")
print("PASS: SNES stable semitone rows, snapped and bounded pitch drag, timing axis, and Genesis percussion preservation")

var rcSPC = [UInt8](phraseSource)
rcSPC[0x23] = 0x1a
rcSPC.replaceSubrange(0xa9..<0xac,with:Array("012".utf8))
rcSPC.replaceSubrange(0xac..<0xb0,with:Array("0000".utf8))
let rcSPCSource = Data(rcSPC)
try FileManager.default.createDirectory(at:testDir,withIntermediateDirectories:false)
let rcImported = try StudioImport.prepare(rcSPCSource,fileExtension:"spc",title:"Release SPC",to:testDir.appendingPathComponent("rc-original-spc.wav"))
require(rcImported.profile?.seconds == 12 && rcImported.editorError == nil, "SPC app import failed before release edits")
let rcTrace = try SPCAnalysis.analyze(rcImported.source,seconds:rcImported.profile!.seconds)
let rcPitch = rcTrace.notes.first{$0.voice==0}!
let rcSwap = rcTrace.notes.first{$0.voice==1}!
let rcShift = [rcPitch.id:2]
let rcTiming = [rcPitch.id:SPCTimingEdit().updated(rcPitch,frames:rcImported.profile!.frames,move:8192,resize:-200)]
let rcAssignments = [StudioFMGroup(ids:[rcSwap.id],instrument:instrumentB,root:60)]
let rcProject = StudioProject(title:"Edited SNES",source:rcImported.source,notes:[],spcPitch:rcShift,spcTiming:rcTiming,fmGroups:rcAssignments)
let rcReopened = try StudioImport.prepare(rcProject.encode(),fileExtension:"vgmstudio",title:"Reopen",to:testDir.appendingPathComponent("rc-reopened-spc.wav"))
require(rcReopened.title == "Edited SNES" && rcReopened.project?.spcPitch == rcShift
    && rcReopened.project?.spcTiming == rcTiming && rcReopened.project?.resolvedFM == rcAssignments,
    "App project reload lost SNES pitch, timing or FM assignment")
let rcOrigWav = try Data(contentsOf:rcImported.render.url)
let rcReopenedWav = try Data(contentsOf:rcReopened.render.url)
require(rcReopenedWav == rcOrigWav,"Reopening an edited SNES project changed its original source audio")
let rcEditedURL = testDir.appendingPathComponent("rc-edited-spc.wav")
_ = try SPCStreamingExport.render(rcReopened.source,profile:rcReopened.profile!,to:rcEditedURL,
    shifts:rcReopened.project!.spcPitch ?? [:],timing:rcReopened.project!.spcTiming ?? [:],swaps:rcReopened.project!.resolvedFM)
let rcEditedWav = try Data(contentsOf:rcEditedURL)
require(rcEditedWav.count == rcOrigWav.count && rcEditedWav != rcOrigWav,"Edited SNES WAV was truncated or unchanged")
let rcMovedPCM = try snesWindow(rcEditedURL,8300..<8950)
require(rms(rcMovedPCM,0,650)>20,"Edited SPC WAV did not contain the saved timing move")
try FileManager.default.removeItem(at:testDir)
print("PASS: SPC app import through pitch, timing, FM replacement, portable project reopen and audible WAV export")

func sf2DirectoryFixture() -> Data {
    func labeled(_ name: String, _ bytes: Data) -> Data {
        var result = Data(name.utf8)
        appendLE(UInt32(bytes.count), to: &result)
        result.append(bytes)
        if !bytes.count.isMultiple(of: 2) { result.append(0) }
        return result
    }
    func preset(_ name: String, _ program: UInt16, _ bank: UInt16, _ bag: UInt16) -> Data {
        var row = Data(name.utf8)
        row.append(Data(repeating: 0, count: 20 - row.count))
        appendLE(program, to: &row); appendLE(bank, to: &row); appendLE(bag, to: &row)
        row.append(Data(repeating: 0, count: 12))
        return row
    }
    let info = labeled("LIST", Data("INFO".utf8) + labeled("ifil", Data([2,0,4,0])) + labeled("INAM", Data([65,66,0])))
    let sampleData = labeled("LIST", Data("sdta".utf8) + labeled("smpl", Data(repeating: 0, count: 256)))
    let rows = preset("Original", 12, 2, 0) + preset("Duplicate", 12, 2, 1)
        + preset("Drum bank", 18, 128, 2) + preset("EOP", 0, 0, 3)
    let data = labeled("LIST", Data("pdta".utf8) + labeled("phdr", rows) +
                       labeled("pbag", Data(repeating: 0, count: 16)))
    return labeled("RIFF", Data("sfbk".utf8) + info + sampleData + data)
}
let sf2Directory = sf2DirectoryFixture()
let sf2Presets = try SoundFontBank.presets(in: sf2Directory)
require(sf2Presets.map(\.name) == ["Original", "Drum bank"] &&
        sf2Presets.map(\.bank) == [2,128] && sf2Presets.map(\.program) == [12,18],
        "SoundFont directory list lost name, address, or priority of duplicate presets")
var renamedSoundFont = SavedSoundFontPreset(bankID: UUID(), preset: sf2Presets[0], name: "Piano II")
let savedSoundFont = try JSONDecoder().decode(SavedSoundFontPreset.self, from: JSONEncoder().encode(renamedSoundFont))
require(savedSoundFont == renamedSoundFont && savedSoundFont.valid, "Renamed SoundFont preset lost its bank or address")
renamedSoundFont.name = " "
require(!renamedSoundFont.valid, "Empty SoundFont preset name was accepted")
require((try? SoundFontBank.presets(in: Data(sf2Directory.dropLast()))) == nil, "Truncated SoundFont bank was accepted")
var corruptChunk = sf2Directory
corruptChunk.replaceSubrange(16..<20, with: [255, 255, 255, 255])
require((try? SoundFontBank.presets(in: corruptChunk)) == nil, "Out-of-bounds SoundFont chunk was accepted")
print("PASS: bounded SoundFont preset directory, duplicate priority, and stable renameable preset reference")

let nativeBankURL = URL(fileURLWithPath: CommandLine.arguments[1])
let nativeBankBytes = try Data(contentsOf: nativeBankURL)
let nativePresets = try SoundFontBank.presets(in: nativeBankBytes)
let embeddedBank = EmbeddedSoundFontBank(id: UUID(), bytes: nativeBankBytes)
let lowPreset = SavedSoundFontPreset(bankID: embeddedBank.id, preset: nativePresets[0], name: "Low saved")
let highPreset = SavedSoundFontPreset(bankID: embeddedBank.id, preset: nativePresets[1], name: "High saved")
let firstFM = dualScore.notes.first!, secondFM = dualScore.notes.last!
let sfLow = SoundFontArrangement().applying(lowPreset, ids: [firstFM.id], bank: embeddedBank)
let sfHigh = SoundFontArrangement().applying(highPreset, ids: [firstFM.id], bank: embeddedBank)
let sfBoth = sfLow.applying(highPreset, ids: [secondFM.id], bank: embeddedBank)
require(sfBoth.banks == [embeddedBank] && sfBoth.ids.count == 2, "Portable mix duplicated its SoundFont bank")
require(sfBoth.keeping([secondFM.id]).groups.first?.preset == highPreset, "SoundFont removal altered other notes")
require(sfBoth.keeping([]).banks.isEmpty, "Unused embedded SoundFont bank not removed")
let genesisProjectWithSoundFont = StudioProject(title: "Portable SF2", source: dualSource, notes: dualScore.notes,
                                                soundFont: sfLow)
let (sfReopened, sfSourceScore) = try StudioProject.open(genesisProjectWithSoundFont.encode())
require(sfReopened.version == 2 && sfReopened.soundFont == sfLow && sfReopened.source == dualSource,
        "Portable Genesis project lost its named SoundFont or raw bank")
require(rejectsProject(StudioProject(title: "Conflicting", source: dualSource, notes: dualScore.notes,
                                    brrAssignment: storedSwap, soundFont: sfLow)), "Same note accepted two conflicting swaps")
var missingBank = sfLow; missingBank.banks = []
require(rejectsProject(StudioProject(title: "Missing", source: dualSource, notes: dualScore.notes,
                                    soundFont: missingBank)), "Project accepted an unavailable SoundFont bank")
let sfDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: sfDirectory, withIntermediateDirectories: false)
func sfWAV(_ name: String, _ assignments: SoundFontArrangement,
           _ brr: [StudioBRRAssignment] = [], _ mask: Int32 = 0) throws -> [Int16] {
    let out = sfDirectory.appendingPathComponent(name + ".wav")
    try GenesisInstrumentMix.render(source: sfReopened.source, score: sfSourceScore, notes: sfReopened.notes,
                                    muteMask: mask, brr: brr, soundFont: assignments, to: out)
    return wavePCM([UInt8](try Data(contentsOf: out)))
}
let otherMuted = Int32(1 << secondFM.channel)
let sfBefore = try sfWAV("before", sfLow, [], otherMuted)
let sfAfter = try sfWAV("reopened", sfReopened.soundFont!, [], otherMuted)
let sfOctave = try sfWAV("octave", sfHigh, [], otherMuted)
let firstFrame = firstFM.start + 1500, lastFrame = firstFM.start + 9000
let lowPitch = hz(sfAfter, start: firstFrame, end: lastFrame)
let highPitch = hz(sfOctave, start: firstFrame, end: lastFrame)
require(sfBefore == sfAfter && rms(sfAfter, firstFrame, lastFrame) > 100, "SF2 WAV changed or went silent on project reopen")
require(lowPitch > 0 && abs(highPitch / lowPitch - 2) < 0.15, "Assigned presets sound alike in the rendered arrangement")
let untouchedBRR = StudioBRRAssignment(ids: [secondFM.id], instrument: reusable)
let twoTypes = try sfWAV("mixed", sfLow, [untouchedBRR])
require(twoTypes != sfAfter && rms(twoTypes, firstFrame, lastFrame) > 100,
        "SoundFont and BRR did not coexist audibly in the arrangement")
try FileManager.default.removeItem(at: sfDirectory)
print("PASS: named SoundFont replaces Genesis notes, banks deduplicate, reopening preserves audible WAV, and BRR coexists")

let sfSPCTrace = try SPCAnalysis.analyze(soundSPC, seconds: 0.2)
let sfSPCNote = sfSPCTrace.notes[0]
let sfNS = SoundFontArrangement().applying(lowPreset, ids: [sfSPCNote.id], bank: embeddedBank, root: 60)
let sfNSHigh = SoundFontArrangement().applying(highPreset, ids: [sfSPCNote.id], bank: embeddedBank, root: 60)
let spcWithSoundFont = StudioProject(title: "Portable SNES SF2", source: soundSPC, notes: [],
                                    spcPitch: [:], soundFont: sfNS)
let (spcSoundFontRestored, spcNoGenesisScore) = try StudioProject.openAny(spcWithSoundFont.encode())
require(spcNoGenesisScore == nil && spcSoundFontRestored.soundFont == sfNS && spcSoundFontRestored.version == 2,
        "SNES project lost the embedded SoundFont or its key-on tuning")
let sfNSProfile = SPCPlaybackProfile(musicFrames: 6400, fadeFrames: 0, voices: [], isCapped: false)
let sfNSDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: sfNSDir, withIntermediateDirectories: false)
func snesSfWAV(_ name: String, _ assignment: SoundFontArrangement, mask: UInt8 = 0) throws -> [Int16] {
    let dst = sfNSDir.appendingPathComponent(name + ".wav")
    _ = try SPCStreamingExport.render(soundSPC, profile: sfNSProfile, to: dst, analysis: sfSPCTrace,
                                     muteMask: mask, soundFont: assignment)
    let data = [UInt8](try Data(contentsOf: dst))
    require(data.count == 44 + 6400*4 && data[24] == 0 && data[25] == 125, "The SoundFont swap changed the SNES WAV clock")
    return wavePCM(data)
}
let snesSounded = try snesSfWAV("swapped", spcSoundFontRestored.soundFont!)
let snesHigh = try snesSfWAV("octave", sfNSHigh)
let snesMuted = try snesSfWAV("mute", sfNS, mask: 1)
let snesSFLowHz = hz(snesSounded, start: 800, end: 5600)
let snesSFHighHz = hz(snesHigh, start: 800, end: 5600)
require(snesSounded != originalSNES && rms(snesSounded, 800, 5600) > 100 &&
        rms(snesMuted, 800, 5600) < 2 && snesSFLowHz > 0 && abs(snesSFHighHz/snesSFLowHz - 2) < 0.12,
        "SNES SoundFont export did not replace the chip voice, distinguish presets, or respect mute")
let curveTest = try SoundFontSampler.render(bankURL: nativeBankURL, preset: nativePresets[0], note: 60, gate: 12_000,
                                            tail: 0, tuning: [.init(frame: 6000, cents: 1200)])
let bendBefore = hz(curveTest, start: 1000,end: 5000), bendAfter = hz(curveTest, start: 7000,end: 11000)
require(bendBefore > 0 && abs(bendAfter / bendBefore - 2) < 0.17,
        "SoundFont playback did not follow a captured pitch bend: \(bendBefore) → \(bendAfter)")
try FileManager.default.removeItem(at: sfNSDir)
print("PASS: portable SNES SoundFont swaps, native-rate WAV and audible in-note pitch movement")

let quickOpened = try StudioImport.open(gzipVGM, fileExtension: "vgz", title: "Quick open")
require(quickOpened.score != nil && quickOpened.source == dualSource, "Metadata-only VGZ open lost the editable score")
let quickSNES = try StudioImport.open(soundSPC, fileExtension: "spc", title: "Quick open")
require(quickSNES.profile != nil && quickSNES.source == soundSPC, "Metadata-only SNES open lost the original profile")
print("PASS: VGM/VGZ and SPC metadata can open without rendering a preview WAV")

let welcomeDemo = try StudioDemo.make()
let demoTrack = try StudioImport.open(welcomeDemo, fileExtension: "vgm", title: StudioDemo.title)
require(demoTrack.title == "After Hours" && Set(demoTrack.score?.notes.map(\.channel) ?? []) == Set([0,1,2]),
        "The built-in example must be a real three-track arrangement")
let audibleDemo = try audio(welcomeDemo)
require(rms(audibleDemo, 1000, 10_000) > 100 && rms(audibleDemo, 44_100, 50_000) > 100,
        "The built-in soundtrack is silent")
print("PASS: built-in demo is editable and renders audible three-voice Genesis music")
let profileStart = DispatchTime.now().uptimeNanoseconds
let measuredProfile = try StudioImport.open(taggedSPC, fileExtension: "spc", title: "82-second test")
let profileMS = Double(DispatchTime.now().uptimeNanoseconds - profileStart) / 1_000_000
let oldPreviewURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
let previewStart = DispatchTime.now().uptimeNanoseconds
let measuredPreview = try StudioImport.original(measuredProfile, to: oldPreviewURL)
let previewMS = Double(DispatchTime.now().uptimeNanoseconds - previewStart) / 1_000_000
try FileManager.default.removeItem(at: oldPreviewURL)
require(measuredPreview.seconds == measuredProfile.profile?.seconds, "Timing comparison used different sources")
print(String(format: "BENCH: 82-second synthetic SPC, host metadata %.2f ms; former eager WAV stage %.2f ms",
             profileMS, previewMS))

do {
    let dense = (0..<40_000).reversed().map { i in
        FMNote(id: i, channel: i % 6, start: i * 1_000, end: i * 1_000 + 600,
               pitch: 60, patch: [])
    } + [FMNote(id: 40_000, channel: 0, start: 1, end: 44_100 * 600, pitch: 60, patch: [])]
    let indexed = RollViewport(dense)
    func flat(_ start: Double, _ end: Double) -> [Int] {
        dense.indices.filter { i in
            Double(dense[i].start) / 44_100 <= end && Double(dense[i].end) / 44_100 >= start
        }
    }
    for (start,end) in [(0.0,1.0),(299.0,301.0),(599.0,601.0),(900.125,900.375),(1000.0,1001.0),(-1.0,1001.0)] {
        require(indexed.indices(from: start, through: end) == flat(start,end),
                "Canvas viewport must match exact selections including held notes and z-order")
    }
    let start = DispatchTime.now().uptimeNanoseconds
    let visibleCount = (0..<240).reduce(into: 0) { count, i in
        let t = 100 + Double(i) * 0.239
        count += indexed.indices(from: t, through: t+0.45).count
    }
    let ms = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
    require(visibleCount > 0, "Viewport benchmark must traverse notes")
    print("BENCH: 40,001 notes, 240 narrow canvas queries, \(visibleCount) matches, \(ms) ms")
}
